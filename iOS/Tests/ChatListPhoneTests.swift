import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The iPhone's chat list on the demo backend: the folder strip, Re-sort Chats with AI, pinned chats moved in Select
/// mode, and Let Suslik Name Them on several chats (the Mac's own Store and ChatsAction code).
@MainActor @Suite(.serialized) struct ChatListPhoneTests {
  static func store() async throws -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    let s = try #require(m.store)
    for _ in 0..<100 where s.chats.count < 3 || s.folders.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    return s
  }

  /// The demo's change events arrive after each call returns: wait for the last.
  static func until(_ what: () -> Bool) async throws {
    for _ in 0..<500 where !what() { try await Task.sleep(for: .milliseconds(20)) }
  }

  // feature: chats.folders.shortcuts
  /// One tab per folder after All Chats, each scrolled to by its own id.
  @Test func folderStripTabs() async throws {
    let s = try await Self.store()
    #expect(!s.folders.isEmpty)
    #expect(FolderStrip.tabId(nil) == "folder-all")
    let tabs: [Int64?] = [nil] + s.folders.map { Optional($0.id) }
    let ids = Set(tabs.map { FolderStrip.tabId($0) })
    #expect(ids.count == s.folders.count + 1, "every tab its own id")
  }

  // feature: chats.folders.rebuild
  /// Re-sort Chats with AI: "Running since…", then done with the new suggestions, never done before the server says so.
  @Test func reSortChatsWithAI() async throws {
    let s = try await Self.store()
    let before = Set(s.suggestions.map(\.id))
    let run = Task { await s.rebuildFolders() }
    try await Self.until { s.foldersRebuild != nil }
    if let r = s.foldersRebuild, r.isRunning {
      #expect(FoldersRebuildBanner.status(r).text().hasPrefix("Running"))
    }
    try await Self.until { s.foldersRebuild?.isRunning == false }
    let r = try #require(s.foldersRebuild)
    let added = Set(s.suggestions.map(\.id)).subtracting(before).count
    #expect(r.phase == .done(newSuggestions: added))
    #expect(added > 0)
    #expect(FoldersRebuildBanner.status(r).text().contains("new folder suggestion"))
    await run.value
  }

  // feature: chats.pins.reorder
  /// Select mode's move among the pinned chats: the whole order, at once here and on the server.
  @Test func movePinnedChats() async throws {
    let s = try await Self.store()
    let other = try #require(s.chats.first { !$0.pinned })
    await s.setPinned(other.id, true)
    try await Self.until { s.pinnedOrder.count >= 2 }
    let pinned = s.pinnedOrder
    let shown = s.chats.map(\.id)
    let order = try #require(PinOrder.moved(shown, pinned: pinned, from: IndexSet(integer: 0), to: 2))
    #expect(order.first == pinned[1] && order[1] == pinned[0], "the top pinned chat moved under the next")
    await s.reorderPins(order)
    #expect(s.pinnedOrder == order)
    let server = try await s.backend.chats().filter(\.pinned).sorted { $0.pinOrder < $1.pinOrder }.map(\.id)
    #expect(server == order, "the server has it: every device gets it")
  }

  // feature: chats.auto_rename
  /// Let Suslik Name Them: two chats or more, each named from its conversation.
  @Test func letSuslikNameSeveral() async throws {
    let s = try await Self.store()
    let chats = Array(s.chats.prefix(2))
    try #require(chats.count == 2)
    let item = ChatsActionItem.autoRename(ChatSelection(chats))
    #expect(item.enabled && item.kind == .autoRename)
    #expect(!ChatsActionItem.autoRename(ChatSelection(Array(chats.prefix(1)))).enabled, "one chat: Rename")
    await ChatsAction(ids: chats.map(\.id), kind: .autoRename).perform(on: s)
    #expect(s.lastError == nil)
    try await Self.until { chats.allSatisfy { !(s.chat($0.id)?.title ?? "").isEmpty } }
    #expect(chats.allSatisfy { !(s.chat($0.id)?.title ?? "").isEmpty }, "each has a name again, Suslik's")
  }
}
