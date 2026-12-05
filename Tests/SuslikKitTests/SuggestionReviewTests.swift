import Foundation
import Testing
@testable import SuslikKit

/// The Suggestions page as a list to go through (owner, 2026-11-16: "when I press on a suggestion I want to see that
/// chat, to see the suggested folder, choose a different one or the same, something 'new folder and find similar'").
/// Demo: folders 1 📁 Folder 1 [101], 2 🗂️ Folder 2 [104, 101], 3 ✉️ Mail [103], 4 🎲 Personal [105], 5 🧳 Trips,
/// 6 💶 Finance; suggestions as the gateway would make them, each with its reason: 1 create 🤝 Suppliers [104, 109],
/// 2 add [102] to 5, 3 merge 1 into 2, 4 add [107] to 4, 5 add [108] to 2. `legacy` adds what an older gateway made:
/// 9 add [110, 111] to 3, without a reason.
@MainActor @Suite struct SuggestionReviewTests {
  func store(legacy: Bool = false) async -> Store {
    let demo = DemoBackend(wordDelay: 0, tidy: true)
    if legacy { await demo.addSuggestion(FolderSuggestion(id: 9, kind: .add, folderId: 3, chatIds: [110, 111])) }
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: demo, outbox: Outbox(url: nil))
    await s.refresh()
    return s
  }

  func members(_ s: Store, _ folder: Int64) -> [Int64] { s.folders.first { $0.id == folder }?.chatIds ?? [] }

  @Test func aManyChatSuggestionIsARowPerChat() async {
    let s = await store(legacy: true)
    #expect(s.reviewItems.map(\.id) == ["1:104", "2:102", "3:0", "4:107", "5:108", "9:110", "9:111"])
    let rows = s.reviewItems.filter { $0.suggestion.id == 9 }
    #expect(rows.map(\.chatTitle) == ["Sample budget", "Vexley notes"] && rows.allSatisfy { $0.folderId == 3 })
    #expect(s.reviewItems[0].kind == .create && s.reviewItems[0].chatId == 104)
    #expect(s.reviewItems[2].kind == .merge && s.reviewItems[2].chatId == nil)
  }

  /// Every row says why, whatever its kind, in the gateway's words (an older row gets one worked out).
  @Test func everySuggestionSaysWhy() async {
    let s = await store(legacy: true)
    #expect(s.reviewItems.map(\.reason) == [
      "2 chats on this, and no folder covers it", "The Golvik trip, like your other Golvik chats", "Its only chat is already in Folder 2",
      "Your morning digest, a personal routine", "Chat A and Chat B together, both in Folder 2", "Like the chats in Mail", "Like the chats in Mail",
    ])
  }

  /// The demo suggests what the gateway would: no new folder an existing one already is, and a merge only of folders
  /// that share their chats (gone once they stop sharing them).
  @Test func theDemoFollowsTheGatewaysRules() async {
    let demo = DemoBackend(wordDelay: 0, tidy: true)
    let v = try! await demo.folders()
    for c in v.suggestions where c.kind == .create {
      #expect(!v.folders.contains { $0.title == c.title || $0.emoji == c.emoji }, "\(c.title) is no second \(c.emoji) folder")
    }
    for c in v.suggestions where c.kind == .add {
      let folder = v.folders.first(where: { $0.id == c.folderId })
      #expect(folder != nil && folder?.chatIds.contains(c.chatIds[0]) == false, "suggestion \(c.id) is for a folder its chat is not in")
    }
    #expect(v.suggestions.contains { $0.kind == .merge })
    _ = try! await demo.removeChat(101, fromFolder: 2)
    let after = try! await demo.folders()
    #expect(!after.suggestions.contains { $0.kind == .merge }, "Folder 1 no longer shares its chat")
  }

  @Test func decidingOneChatSelectsTheNextAndKeepsTheRest() async {
    let s = await store(legacy: true)
    s.reviewSelection = "9:110"
    await s.decide(s.reviewItem!, accept: true)              // Return
    #expect(members(s, 3).contains(110))
    #expect(s.reviewSelection == "9:111", "the next row, as Mail after archiving")
    #expect(s.suggestions.first { $0.id == 9 }?.chatIds == [111], "the other chat still waits")
    await s.refresh()
    #expect(s.suggestions.first { $0.id == 9 }?.chatIds == [111] && members(s, 3).contains(110), "the server agrees")
    await s.decide(s.reviewItem!, accept: false)             // ⌫ on the last row: the one before it
    #expect(s.reviewSelection == "5:108" && !members(s, 3).contains(111))
    await s.refresh()
    #expect(!s.suggestions.contains { $0.id == 9 })
    // A dismissed chat is not offered for that folder again.
    let again = await s.findSimilar(folderId: 3)
    #expect(!s.suggestions.filter { again.contains($0.id) }.contains { $0.chatIds.contains(111) })
  }

  @Test func decidingTheFirstRowMovesDown() async {
    let s = await store()
    s.reviewSelection = "1:104"
    await s.decide(s.reviewItem!, accept: true)
    #expect(s.reviewSelection == "2:102")
    #expect(s.folders.contains { $0.title == "Suppliers" && $0.chatIds == [104, 109] })
  }

  @Test func chooseAnotherFolderPutsTheChatThereAndDismissesTheSuggestion() async {
    let s = await store()
    s.reviewSelection = "2:102"                               // Trip to Golvik, suggested for 🧳 Trips
    await s.choose(4, for: s.reviewItem!)
    #expect(members(s, 4).contains(102) && !members(s, 5).contains(102))
    #expect(!s.suggestions.contains { $0.id == 2 } && s.reviewSelection == "3:0")
    await s.refresh()
    #expect(members(s, 4).contains(102) && !members(s, 5).contains(102) && !s.suggestions.contains { $0.id == 2 })
    // The suggested folder in that menu is the same as Add.
    s.reviewSelection = "5:108"
    await s.choose(2, for: s.reviewItem!)
    #expect(members(s, 2).contains(108) && s.reviewSelection == "4:107")
    // A new-folder suggestion's chats can go to an existing folder instead; no new folder is made.
    let folders = s.folders.count
    await s.choose(4, for: s.reviewItems.first { $0.suggestion.id == 1 }!)
    #expect(members(s, 4).contains(104) && members(s, 4).contains(109) && s.folders.count == folders && !s.suggestions.contains { $0.id == 1 })
  }

  @Test func newFolderThenFindSimilarPutsItsFindsOnTopAndSelectsThem() async {
    let s = await store()
    s.reviewSelection = "4:107"                               // Morning digest, suggested for 🎲 Personal
    let f = await s.newFolder(title: "Money", emoji: "💸", for: s.reviewItem!)
    #expect(f != nil && f.map { "\($0.emoji) \($0.title) \($0.chatIds)" } == "💸 Money [107]")
    #expect(!s.suggestions.contains { $0.id == 4 }, "the chat's suggestion is answered")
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
    let f = await s.newFolder(title: "Vendors", emoji: "🏭", for: item)
    #expect(f?.chatIds == [104, 109] && !s.suggestions.contains { $0.id == 1 })
    await s.refresh()
    #expect(!s.folders.contains { $0.title == "Suppliers" } && s.folders.contains { $0.title == "Vendors" })
  }
}
