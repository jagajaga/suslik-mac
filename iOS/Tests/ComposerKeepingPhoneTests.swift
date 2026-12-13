import Foundation
import SwiftUI
import Testing
import UIKit
import UniformTypeIdentifiers
import SuslikKit
@testable import SuslikUI
@testable import Suslik

/// The iPhone message box's draft (kept per chat with its files and reply, the same on his other devices), its own
/// Paste taking pictures and files, and the chat's text size, on the demo.
@MainActor @Suite(.serialized) struct ComposerKeepingPhoneTests {
  private func demo() async throws -> (Store, Int64) {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    let store = try #require(m.store)
    await store.refresh()
    let chat = try #require(store.chats(inFolder: nil).first)
    return (store, chat.id)
  }

  /// A minute from now (ms): newer than anything made here during the test.
  private var later: Int64 { Int64(Date().timeIntervalSince1970 * 1000) + 60_000 }

  private func file(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let url = dir.appendingPathComponent(name)
    try Data("milk, bread".utf8).write(to: url)
    return url
  }

  // feature: chat.drafts
  @Test func aDraftKeepsItsWordsFilesAndReply() async throws {
    let (store, chatId) = try await demo()
    let list = try file("Shopping list.txt")
    let gone = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
    store.drafts.set(ChatDraft(text: "And the receipts", files: [list, gone], replyTo: 7, replyQuote: "the budget"), for: chatId)
    let kept = try #require(store.drafts[chatId])
    #expect(kept.text == "And the receipts")
    #expect(kept.replyTo == 7 && kept.replyQuote == "the budget")
    #expect(ComposerDraftSync.kept(kept.files) == [list], "a copy the system cleared is left out")
    #expect(ComposerDraftSync.kept(nil).isEmpty)
  }

  // feature: chats.sync.drafts
  @Test func anotherDevicesDraftComesInAndTheFilesHereStay() async throws {
    let (store, chatId) = try await demo()
    let list = try file("Shopping list.txt")
    store.drafts.set(ChatDraft(text: "And the", files: [list]), for: chatId)
    let before = store.draftArrivals[chatId] ?? 0
    store.applyRemoteDraft(RemoteDraft(chatId: chatId, text: "And the receipts", replyTo: ReplyTo(messageId: 7, quote: "the budget"),
                                       updatedAt: later, device: "Mac"))
    let now = try #require(store.drafts[chatId])
    #expect(now.text == "And the receipts")
    #expect(now.replyTo == 7 && now.replyQuote == "the budget")
    #expect(now.files == [list], "files picked on this iPhone stay")
    #expect((store.draftArrivals[chatId] ?? 0) == before + 1, "the open message box is told")
    // Sent or cleared on the other device: the words and the reply go here too.
    store.applyRemoteDraft(RemoteDraft(chatId: chatId, updatedAt: later + 1, device: "Mac"))
    #expect((store.drafts[chatId]?.text ?? "") == "")
    #expect(store.drafts[chatId]?.replyTo == nil)
  }

  // feature: chats.sync.drafts
  @Test func whileHeTypesHereHisWordsStay() async throws {
    let (store, chatId) = try await demo()
    store.composerFocused(chatId, true)
    store.drafts.set(ChatDraft(text: "Half a thought"), for: chatId)
    #expect(store.composerBusy(chatId))
    store.applyRemoteDraft(RemoteDraft(chatId: chatId, text: "Other words", updatedAt: later, device: "Mac"))
    #expect(store.drafts[chatId]?.text == "Half a thought")
    store.composerFocused(chatId, false)
    #expect(!store.composerBusy(chatId))
  }

  // feature: chat.paste
  @Test func picturesAndFilesPasteIntoTheComposerAndWordsAsWords() {
    #expect(ComposerPaste.attaches([UTType.png.identifier]))
    #expect(ComposerPaste.attaches([UTType.jpeg.identifier, UTType.heic.identifier]))
    #expect(ComposerPaste.attaches([UTType.pdf.identifier]))
    #expect(ComposerPaste.attaches([UTType.fileURL.identifier, UTType.utf8PlainText.identifier]), "a copied file, whatever it holds")
    #expect(!ComposerPaste.attaches([UTType.utf8PlainText.identifier]))
    #expect(!ComposerPaste.attaches([UTType.rtf.identifier, UTType.png.identifier, UTType.utf8PlainText.identifier]),
            "words that come with a picture of themselves paste as words")
    #expect(!ComposerPaste.attaches([UTType.url.identifier]))
  }

  // feature: chat.paste
  @Test func theMessageBoxsTextViewTakesPictures() {
    let view = UITextView()
    let paste = ComposerPaste()
    paste.attach(to: view)
    #expect(view.pasteDelegate !== paste, "not while the message box does not have the keyboard")
    paste.active = true
    paste.attach(to: view)
    #expect(view.pasteDelegate === paste)
    let accepts = view.pasteConfiguration?.acceptableTypeIdentifiers ?? []
    #expect(accepts.contains(UTType.png.identifier) && accepts.contains(UTType.fileURL.identifier))
  }

  // feature: chat.text_size
  @Test func theChatTextSizeHasTheMacsStepsAndPicksTheIPhonesSize() {
    #expect(TextSize.bigger(1) == 1.1 && TextSize.smaller(1) == 0.9)
    #expect(TextSize.bigger(2) == 2 && TextSize.smaller(0.8) == 0.8)
    #expect(TextSize.nearestStep(1.3) == 5)
    #expect(TextSize.typeSize(1, base: .large) == .large)
    #expect(TextSize.typeSize(1, base: .xxLarge) == .xxLarge, "his own system text size is where it starts")
    #expect(TextSize.typeSize(0.8, base: .large) == .xSmall)
    #expect(TextSize.typeSize(1.1, base: .large) == .xLarge)
    #expect(TextSize.typeSize(1.35, base: .large) == .xxxLarge)
    #expect(TextSize.typeSize(2, base: .large) == .accessibility2)
    var last = DynamicTypeSize.xSmall
    for s in TextSize.steps {
      let t = TextSize.typeSize(s, base: .large)
      #expect(t >= last, "a bigger step is never smaller (\(s))")
      last = t
    }
  }
}
