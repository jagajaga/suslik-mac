import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The chat list's Select mode on the iPhone, on the demo backend: the actions its bottom bar offers and what they do
/// (ChatsAction.perform, the Mac's own).
@MainActor @Suite(.serialized) struct ChatsSelectPhoneTests {
  static func store() async throws -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    let s = try #require(m.store)
    for _ in 0..<100 where s.chats.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
    return s
  }

  /// The demo's change events arrive after each call returns, each with the state as it was then: wait for the last.
  static func until(_ what: () -> Bool) async throws {
    for _ in 0..<150 where !what() { try await Task.sleep(for: .milliseconds(20)) }
  }

  // feature: chats.multiselect
  /// Pin, mute, mark read and archive several chats at once, with Mail's rule for the words of a mixed selection.
  @Test func actOnSeveral() async throws {
    let s = try await Self.store()
    let ids = Array(s.chats.prefix(3).map(\.id))
    try #require(ids.count == 3)
    let words = ChatsActionItem.all(ChatSelection(s.chats.filter { ids.contains($0.id) })).map(\.title)
    #expect(words.contains("Delete 3 Chats…"))

    await ChatsAction(ids: ids, kind: .pin).perform(on: s)
    try await Self.until { ids.allSatisfy { s.chat($0)?.pinned == true } }
    #expect(ids.allSatisfy { s.chat($0)?.pinned == true })
    #expect(ChatsActionItem.all(ChatSelection(ids.compactMap { s.chat($0) })).contains { $0.kind == .unpin }, "all pinned: Unpin")
    await ChatsAction(ids: ids, kind: .mute).perform(on: s)
    try await Self.until { ids.allSatisfy { s.chat($0)?.muted == true } }
    #expect(ids.allSatisfy { s.chat($0)?.muted == true })
    await ChatsAction(ids: ids, kind: .read).perform(on: s)
    try await Self.until { ids.allSatisfy { (s.chat($0)?.unreadCount ?? 0) == 0 && s.chat($0)?.markedUnread != true } }
    #expect(ids.allSatisfy { (s.chat($0)?.unreadCount ?? 0) == 0 && s.chat($0)?.markedUnread != true })
    await ChatsAction(ids: ids, kind: .archive).perform(on: s)
    try await Self.until { ids.allSatisfy { id in s.archived.contains { $0.id == id } && !s.chats.contains { $0.id == id } } }
    #expect(ids.allSatisfy { id in s.archived.contains { $0.id == id } && !s.chats.contains { $0.id == id } })
  }

  // feature: chats.merge
  /// New Chat About These: 2 to 10 chats; the server's new chat comes back to be opened.
  @Test func newChatAboutThese() async throws {
    let s = try await Self.store()
    let two = Array(s.chats.prefix(2))
    #expect(!ChatsActionItem.merge(ChatSelection(Array(two.prefix(1)))).enabled, "one chat is not enough")
    #expect(ChatsActionItem.merge(ChatSelection(two)).enabled)
    let made = try #require(await ChatsAction(ids: two.map(\.id), kind: .merge).perform(on: s))
    #expect(!two.contains { $0.id == made.id })
    #expect(s.chat(made.id) != nil, "the new chat is in the list, to open")
  }
}
