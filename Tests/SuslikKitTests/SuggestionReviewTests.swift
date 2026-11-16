import Foundation
import Testing
@testable import SuslikKit

/// The Suggestions page as a list to go through (owner, 2026-11-16: "when I press on a suggestion I want to see that
/// chat, to see the suggested folder, choose a different one or the same, something 'new folder and find similar'").
/// Demo: folders 1 📁 Folder 1 [101], 2 🗂️ Folder 2 [104, 101], 3 ✉️ Mail [103], 4 🎲 Personal [105]; suggestions
/// 1 create ✈️ Travel [102], 2 add [105] to 1, 3 merge 3 into 4, 4 add [108, 107] to 2.
@MainActor @Suite struct SuggestionReviewTests {
  func store() async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh()
    return s
  }

  func members(_ s: Store, _ folder: Int64) -> [Int64] { s.folders.first { $0.id == folder }?.chatIds ?? [] }

  @Test func aManyChatSuggestionIsARowPerChat() async {
    let s = await store()
    #expect(s.reviewItems.map(\.id) == ["1:102", "2:105", "3:0", "4:108", "4:107"])
    let rows = s.reviewItems.filter { $0.suggestion.id == 4 }
    #expect(rows.map(\.chatTitle) == ["Chat A + Chat B", "Morning digest"] && rows.allSatisfy { $0.folderId == 2 })
    #expect(s.reviewItems[0].kind == .create && s.reviewItems[0].chatId == 102)
    #expect(s.reviewItems[2].kind == .merge && s.reviewItems[2].chatId == nil)
  }

  @Test func decidingOneChatSelectsTheNextAndKeepsTheRest() async {
    let s = await store()
    s.reviewSelection = "4:108"
    await s.decide(s.reviewItem!, accept: true)              // Return
    #expect(members(s, 2).contains(108))
    #expect(s.reviewSelection == "4:107", "the next row, as Mail after archiving")
    #expect(s.suggestions.first { $0.id == 4 }?.chatIds == [107], "the other chat still waits")
    await s.refresh()
    #expect(s.suggestions.first { $0.id == 4 }?.chatIds == [107] && members(s, 2).contains(108), "the server agrees")
    await s.decide(s.reviewItem!, accept: false)             // ⌫ on the last row: the one before it
    #expect(s.reviewSelection == "3:0" && !members(s, 2).contains(107))
    await s.refresh()
    #expect(!s.suggestions.contains { $0.id == 4 })
    // A dismissed chat is not offered for that folder again.
    let again = await s.findSimilar(folderId: 2)
    #expect(!s.suggestions.filter { again.contains($0.id) }.contains { $0.chatIds.contains(107) })
  }

  @Test func decidingTheFirstRowMovesDown() async {
    let s = await store()
    s.reviewSelection = "1:102"
    await s.decide(s.reviewItem!, accept: true)
    #expect(s.reviewSelection == "2:105")
    #expect(s.folders.contains { $0.title == "Travel" && $0.chatIds == [102] })
  }

  @Test func chooseAnotherFolderPutsTheChatThereAndDismissesTheSuggestion() async {
    let s = await store()
    s.reviewSelection = "2:105"                               // Week plan, suggested for 📁 Folder 1
    await s.choose(2, for: s.reviewItem!)
    #expect(members(s, 2).contains(105) && !members(s, 1).contains(105))
    #expect(!s.suggestions.contains { $0.id == 2 } && s.reviewSelection == "3:0")
    await s.refresh()
    #expect(members(s, 2).contains(105) && !members(s, 1).contains(105) && !s.suggestions.contains { $0.id == 2 })
    // The suggested folder in that menu is the same as Add.
    s.reviewSelection = "4:108"
    await s.choose(2, for: s.reviewItem!)
    #expect(members(s, 2).contains(108) && s.reviewSelection == "4:107")
    // A new-folder suggestion's chats can go to an existing folder instead; no new folder is made.
    let folders = s.folders.count
    await s.choose(4, for: s.reviewItems.first { $0.suggestion.id == 1 }!)
    #expect(members(s, 4).contains(102) && s.folders.count == folders && !s.suggestions.contains { $0.id == 1 })
  }

  @Test func newFolderThenFindSimilarPutsItsFindsOnTopAndSelectsThem() async {
    let s = await store()
    s.reviewSelection = "4:107"                               // Morning digest, suggested for 🗂️ Folder 2
    let f = await s.newFolder(title: "Money", emoji: "💸", for: s.reviewItem!)
    #expect(f != nil && f.map { "\($0.emoji) \($0.title) \($0.chatIds)" } == "💸 Money [107]")
    #expect(s.suggestions.first { $0.id == 4 }?.chatIds == [108], "the chat's suggestion is answered, the other chat waits")
    guard case .found(let n)? = s.similarSearch?.state else { Issue.record("no search result"); return }
    #expect(n > 0)
    let similar = s.reviewItems.prefix(n)
    #expect(similar.allSatisfy { $0.suggestion.source == "similar" && $0.folderId == f?.id && $0.chatId != 107 })
    #expect(s.reviewSelection == similar.first?.id, "the finds come up first, selected, to step through")
    // Stepping through them: Add, and the selection moves on to the next find.
    let first = s.reviewItem!
    await s.decide(first, accept: true)
    #expect(members(s, f!.id).contains(first.chatId!))
    if n > 1 { #expect(s.reviewSelection == similar.dropFirst().first?.id) }
    await s.refresh()
    #expect(members(s, f!.id).contains(first.chatId!) && members(s, f!.id).contains(107))
  }

  @Test func aCreateSuggestionCanBeNamedByTheOwner() async {
    let s = await store()
    let item = s.reviewItems.first { $0.kind == .create }!
    let f = await s.newFolder(title: "Trips", emoji: "🧳", for: item)
    #expect(f?.chatIds == [102] && !s.suggestions.contains { $0.id == 1 })
    await s.refresh()
    #expect(!s.folders.contains { $0.title == "Travel" } && s.folders.contains { $0.title == "Trips" })
  }
}
