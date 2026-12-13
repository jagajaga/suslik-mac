import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The iPhone's Suggestions page on the demo backend: what its rows, decision bar, Find Similar and Select do (the
/// Store's rules, the Mac's own).
@MainActor @Suite(.serialized) struct SuggestionsPhoneTests {
  static func store() async throws -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    let s = try #require(m.store)
    for _ in 0..<100 where s.reviewItems.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    #expect(!s.reviewItems.isEmpty, "the demo's suggestions")
    #expect(s.reviewCount > 0, "the chat list's Folder Suggestions row")
    return s
  }

  // feature: chats.folders.suggestions.review
  /// A row's decision: Add puts its chat in the suggested folder and the row goes; Choose Another Folder puts it there
  /// instead; Dismiss drops it.
  @Test func decideOneChat() async throws {
    let s = try await Self.store()
    let adds = s.reviewItems.filter { $0.kind == .add && $0.chatId != nil }
    let first = try #require(adds.first)
    await s.decide(first, accept: true)
    #expect(!s.reviewItems.contains { $0.id == first.id })
    #expect(s.folders.first { $0.id == first.folderId }?.chatIds.contains(first.chatId!) == true)
    if let second = s.reviewItems.first(where: { $0.kind == .add && $0.chatId != nil }),
       let other = s.folders.first(where: { $0.id > 0 && $0.id != second.folderId }) {
      await s.choose(other.id, for: second)
      #expect(!s.reviewItems.contains { $0.id == second.id })
      #expect(s.folders.first { $0.id == other.id }?.chatIds.contains(second.chatId!) == true)
    }
    if let third = s.reviewItems.first {
      await s.decide(third, accept: false)
      #expect(!s.reviewItems.contains { $0.id == third.id } && s.folderError == nil)
    }
  }

  // feature: chats.folders.similar
  /// Find Similar Chats for a folder: the note above the list says what it found, and the finds come first.
  @Test func findSimilar() async throws {
    let s = try await Self.store()
    let f = try #require(s.folders.first { $0.id > 0 })
    let found = await s.findSimilar(folderId: f.id)
    let note = try #require(s.similarSearch)
    #expect(note.folderId == f.id)
    if case .found = note.state {} else { Issue.record("the note says what it found: \(note.state)") }
    if let hit = found.first { #expect(s.reviewItems.first?.suggestion.id == hit, "the finds on top") }
    s.dismissSimilarSearch()
    #expect(s.similarSearch == nil)
  }

  // feature: chats.folders.suggestions.multiselect
  /// Select several: what Accept All does, line by line; Dismiss takes them all out.
  @Test func decideSeveral() async throws {
    let s = try await Self.store()
    let picked = Array(s.reviewItems.prefix(2))
    try #require(picked.count == 2)
    let text = SuggestionsActionText(store: s, batch: SuggestionBatch(picked))
    #expect(!text.lines.isEmpty && text.dismiss == "Dismiss 2…")
    await s.decide(picked, .dismiss)
    #expect(!s.reviewItems.contains { r in picked.contains { $0.id == r.id } } && s.folderError == nil)
  }
}
