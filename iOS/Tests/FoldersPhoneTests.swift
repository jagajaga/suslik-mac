import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Folders on the iPhone's chat list, on the demo backend: what its folder menu, its chats' menus and the Folders page do.
@MainActor @Suite(.serialized) struct FoldersPhoneTests {
  static func store() async throws -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    let s = try #require(m.store)
    for _ in 0..<100 where s.folders.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!s.folders.isEmpty, "the demo's folders")
    return s
  }

  /// The demo's change events arrive after each call returns, each with the state as it was then: wait for the last.
  static func until(_ what: () -> Bool) async throws {
    for _ in 0..<150 where !what() { try await Task.sleep(for: .milliseconds(20)) }
  }

  // feature: chats.folders.manage
  /// New Folder with a chat (FolderSheet), rename it, put another chat in and take it out (ChatFolderMenu), move it to
  /// the top (the Folders page's drag), delete it.
  @Test func makeRenameFillReorderDelete() async throws {
    let s = try await Self.store()
    let chats = s.chats.prefix(2).map(\.id)
    try #require(chats.count == 2)
    let f = try #require(await s.createFolder(title: " Trips ", emoji: "✈️", chatIds: [chats[0]]))
    #expect(f.title == "Trips" && s.folders.last?.id == f.id && s.chats(inFolder: f.id).map(\.id) == [chats[0]])

    await s.updateFolder(f.id, title: "Travel", emoji: "🧳")
    try await Self.until { s.folders.first { $0.id == f.id }?.title == "Travel" }
    #expect(s.folders.first { $0.id == f.id }.map { "\($0.emoji) \($0.title)" } == "🧳 Travel")

    await s.toggle(chats[1], in: f.id)
    try await Self.until { s.folders.first { $0.id == f.id }?.chatIds.contains(chats[1]) == true }
    #expect(s.folders.first { $0.id == f.id }?.chatIds.contains(chats[1]) == true)
    await s.toggle(chats[1], in: f.id)
    try await Self.until { s.folders.first { $0.id == f.id }?.chatIds.contains(chats[1]) == false }
    #expect(s.folders.first { $0.id == f.id }?.chatIds.contains(chats[1]) == false)

    let last = try #require(s.folders.firstIndex { $0.id == f.id })
    await s.moveFolders(from: IndexSet(integer: last), to: 0)
    try await Self.until { s.folders.first?.id == f.id }
    #expect(s.folders.first?.id == f.id)

    await s.deleteFolder(f.id)
    try await Self.until { !s.folders.contains { $0.id == f.id } }
    #expect(!s.folders.contains { $0.id == f.id } && s.folderError == nil)
  }

  // feature: chats.folders.suggestions
  /// The banner above a folder's chats: the server's suggestions about it, each accepted or dismissed whole.
  @Test func suggestionsAboutAFolderAreDecided() async throws {
    let s = try await Self.store()
    let (folder, pending) = try #require(s.folders.lazy.map { f in (f, s.suggestions(about: f.id)) }.first { !$0.1.isEmpty },
                                          "the demo has a suggestion about one of its folders")
    let first = try #require(pending.first)
    await s.decide(first, accept: false)
    #expect(!s.suggestions(about: folder.id).contains { $0.id == first.id })
    if let next = s.suggestions(about: folder.id).first {
      await s.decide(next, accept: true)
      #expect(!s.suggestions.contains { $0.id == next.id } && s.folderError == nil)
    }
  }
}
