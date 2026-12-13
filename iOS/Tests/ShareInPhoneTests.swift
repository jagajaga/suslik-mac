import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Files another app opens in Suslik on the iPhone (feature: share_in): a new chat, the files in its composer, a text
/// file's words in its message field, nothing sent.
// feature: share_in
@MainActor @Suite struct ShareInPhoneTests {
  /// A text file comes in as its words; any other file (a CSV, a picture) as the file.
  @Test func aTextFileBecomesWordsAndTheRestStayFiles() throws {
    let files = PhoneShareIn.demoFiles()
    let split = ShareIn.split(files)
    #expect(split.files.map(\.lastPathComponent) == ["Supplier calls.csv"])
    #expect(split.text == "Which supplier should we call again this week?")
    #expect(PhoneShareIn.isInbox(URL(fileURLWithPath: "/var/mobile/Containers/Data/Application/X/Documents/Inbox/a.pdf")))
    #expect(!PhoneShareIn.isInbox(files[0]))
  }

  /// Opened in the app: a link to a file waits for the account, then a new chat holds the file in its composer and the
  /// words as its draft; nothing is sent.
  @Test func aSharedFileOpensANewChatWithItInTheComposer() async throws {
    let m = PhoneModel()
    m.persists = false
    m.open(Session(server: "https://share.example", token: "share-token", ownerName: "Owner", botName: "Bot"), backend: DemoBackend(wordDelay: 0), persist: false)
    let store = try #require(m.store)
    for _ in 0..<50 where store.chats.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    let files = PhoneShareIn.demoFiles()
    for f in files { m.handle(f) }
    #expect(m.sharedIn == files, "a file is held for PhoneRoot, never opened as a link")
    let before = store.chats.count
    let id = try #require(await PhoneShareIn.open(files, in: store))
    #expect(store.chat(id) != nil)
    #expect(store.chats.count == before + 1)
    let shared = try #require(store.incoming[id])
    #expect(shared.files.map(\.lastPathComponent) == ["Supplier calls.csv"])
    #expect(shared.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "the composer's own copies")
    #expect(store.drafts[id]?.text == "Which supplier should we call again this week?")
    #expect((store.messages[id] ?? []).isEmpty, "nothing is sent until he sends it")
  }
}
