import Foundation
import Testing
@testable import SuslikKit

/// Several suggestions selected and decided together (feature: chats.folders.suggestions.multiselect; owner,
/// 2026-11-16: "I want to be able to multi select suggestions and do batch actions").
/// Demo: folders 1 📁 Folder 1 [101], 2 🗂️ Folder 2 [104, 101], 3 ✉️ Mail [103], 4 🎲 Personal [105], 5 🧳 Trips,
/// 6 💶 Finance; suggestions 1 create 🤝 Suppliers [104, 109], 2 add [102] to 5, 3 merge 1 into 2, 4 add [107] to 4,
/// 5 add [108] to 2. Rows: "1:104", "2:102", "3:0", "4:107", "5:108". `legacy`: an older gateway's 9 add [110, 111] to 3.
@MainActor @Suite struct SuggestionBatchTests {
  /// The demo server, refusing the decisions about some chats or suggestions, out of reach when asked for the folders,
  /// or holding its answers until released (to look at what is shown meanwhile).
  actor Picky: Backend {
    let demo = DemoBackend(wordDelay: 0, tidy: true)
    let refusedChats: Set<Int64>
    let refusedSuggestions: Set<Int64>
    let refusesNewFolders: Bool
    var offline = false
    var holding = false
    var waiting: [CheckedContinuation<Void, Never>] = []
    var calls: [String] = []
    var held: Int { waiting.count }

    init(refusedChats: Set<Int64> = [], refusedSuggestions: Set<Int64> = [], refusesNewFolders: Bool = false) {
      self.refusedChats = refusedChats; self.refusedSuggestions = refusedSuggestions; self.refusesNewFolders = refusesNewFolders
    }

    func goOffline() { offline = true }
    func legacy() async { await demo.addSuggestion(FolderSuggestion(id: 9, kind: .add, folderId: 3, chatIds: [110, 111])) }
    func hold() { holding = true }
    func release() { holding = false; for w in waiting { w.resume() }; waiting = [] }
    private func gate() async { if holding { await withCheckedContinuation { waiting.append($0) } } }
    private var no: GatewayError { GatewayError(status: 500, message: "Server error") }

    func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session { try await demo.login(username: username, password: password, totp: totp, deviceName: deviceName) }
    func chats() async throws -> [Chat] { try await demo.chats() }
    func folders() async throws -> FolderView {
      if offline { throw GatewayError(status: 0, message: "offline") }
      return try await demo.folders()
    }
    func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder {
      if refusesNewFolders { throw no }
      return try await demo.createFolder(title: title, emoji: emoji, chatIds: chatIds)
    }
    func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder { try await demo.updateFolder(id: id, title: title, emoji: emoji) }
    func deleteFolder(id: Int64) async throws { try await demo.deleteFolder(id: id) }
    func reorderFolders(ids: [Int64]) async throws -> FolderView { try await demo.reorderFolders(ids: ids) }
    func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder {
      calls.append("add \(chatId) to \(folderId)")
      await gate()
      if refusedChats.contains(chatId) { throw no }
      return try await demo.addChat(chatId, toFolder: folderId)
    }
    func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder { try await demo.removeChat(chatId, fromFolder: folderId) }
    func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView { try await decideSuggestion(id: id, accept: accept, chatId: nil) }
    func decideSuggestion(id: Int64, accept: Bool, chatId: Int64?) async throws -> FolderView {
      calls.append("\(accept ? "accept" : "dismiss") \(id):\(chatId ?? 0)")
      await gate()
      if refusedSuggestions.contains(id) || chatId.map({ refusedChats.contains($0) }) == true { throw no }
      return try await demo.decideSuggestion(id: id, accept: accept, chatId: chatId)
    }
    func similarChats(folderId: Int64) async throws -> [FolderSuggestion] { try await demo.similarChats(folderId: folderId) }
    func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, before: before, limit: limit) }
    func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, after: after, limit: limit) }
    func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message { throw no }
    func createChat(title: String?) async throws -> Chat { throw no }
    func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat { throw no }
    func deleteChat(chatId: Int64) async throws { throw no }
    func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] { [] }
    func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] { throw no }
    func markRead(chatId: Int64, messageId: Int64) async throws {}
    func upload(fileURL: URL, mimeType: String) async throws -> SuslikKit.Attachment { throw no }
    func fileData(fileId: String) async throws -> Data { Data() }
    func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { throw no }
    func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { throw no }
    func favourites(limit: Int) async throws -> [Favourite] { [] }
    func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) { ([], nil) }
    func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { throw no }
    func dossier(pid: String) async throws -> PersonDossier { try await demo.dossier(pid: pid) }
    func meeting(id: String) async throws -> MeetingDetail { try await demo.meeting(id: id) }
    nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> { AsyncThrowingStream { _ in } }
  }

  func store(_ backend: Backend = DemoBackend(wordDelay: 0, tidy: true), legacy: Bool = false) async -> Store {
    if legacy {
      if let p = backend as? Picky { await p.legacy() }
      if let d = backend as? DemoBackend { await d.addSuggestion(FolderSuggestion(id: 9, kind: .add, folderId: 3, chatIds: [110, 111])) }
    }
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    return s
  }

  func members(_ s: Store, _ folder: Int64) -> [Int64] { s.folders.first { $0.id == folder }?.chatIds ?? [] }
  func rows(_ s: Store) -> [String] { s.reviewItems.map(\.id) }
  func items(_ s: Store, _ ids: [String]) -> [SuggestionItem] { s.reviewItems.filter { ids.contains($0.id) } }

  // MARK: the selection

  @Test func severalRowsAreSelectedTogetherAndOneClickGoesBackToOne() async {
    let s = await store()
    s.pick(["5:108"])
    #expect(s.reviewPicked.map(\.id) == ["5:108"] && s.reviewChosen.isEmpty && s.reviewSelection == "5:108")
    s.pick(["5:108", "2:102"])                                // ⌘-click
    #expect(s.reviewPicked.map(\.id) == ["2:102", "5:108"], "in the list's order")
    #expect(s.reviewSelection == "2:102", "the row clicked last is the current one")
    s.pick(Set(rows(s)))                                      // ⌘A
    #expect(s.reviewPicked.count == 5)
    s.pick(["3:0"])
    #expect(s.reviewPicked.map(\.id) == ["3:0"] && s.reviewChosen.isEmpty)
  }

  @Test func aRowOutsideTheSelectionIsDecidedAloneAndTheSelectionStays() async {
    let s = await store()
    s.pick(["4:107", "5:108"])
    await s.decide(items(s, ["2:102"])[0], accept: false)     // its context menu: Finder's rule
    #expect(rows(s) == ["1:104", "3:0", "4:107", "5:108"])
    #expect(s.reviewPicked.map(\.id) == ["4:107", "5:108"])
    await s.decide(items(s, ["1:104"]), .dismiss)
    #expect(rows(s) == ["3:0", "4:107", "5:108"] && s.reviewPicked.map(\.id) == ["4:107", "5:108"])
  }

  @Test func rowsThatGoAwayElsewhereLeaveTheSelection() async {
    let s = await store()
    s.pick(["2:102", "4:107", "5:108"])
    // Decided on another device: suggestions 4 and 5 are gone.
    s.apply(.folders(FolderView(folders: s.folders, suggestions: s.suggestions.filter { $0.id != 4 && $0.id != 5 })))
    s.settleReviewSelection()
    #expect(s.reviewPicked.map(\.id) == ["2:102"] && s.reviewChosen.isEmpty && s.reviewSelection == "2:102")
  }

  // MARK: the count

  @Test func theSidebarTheHeaderAndTheListCountTheSameRows() async {
    let s = await store(legacy: true)
    // Six suggestions, seven rows: the older one about two chats is a row per chat.
    #expect(s.suggestions.count == 6 && s.reviewItems.count == 7)
    #expect(s.reviewCount == 7)
    await s.decide(items(s, ["9:110"])[0], accept: true)
    #expect(s.reviewCount == 6 && s.reviewItems.count == 6, "one chat of a suggestion decided: one row fewer")
    await s.decide(items(s, ["2:102", "9:111"]), .dismiss)
    #expect(s.reviewCount == 4 && s.reviewItems.count == 4)
    await s.decide(items(s, ["3:0"]), .accept)
    #expect(s.reviewCount == s.reviewItems.count)
    await s.refresh()
    #expect(s.reviewCount == s.reviewItems.count && s.reviewCount == 3)
    let f = s.folders[0].id
    _ = await s.findSimilar(folderId: f)
    #expect(s.reviewCount == s.reviewItems.count && s.reviewCount > 3, "Find Similar's rows count too")
  }

  // MARK: Accept All

  @Test func theBreakdownSaysHowManyGoWhere() async {
    let s = await store(legacy: true)
    let chats = SuggestionBatch(items(s, ["5:108", "9:110", "9:111"]))
    #expect(chats.breakdown == [.add(count: 1, folderId: 2), .add(count: 2, folderId: 3)])
    let mixed = SuggestionBatch(s.reviewItems.filter { $0.suggestion.id != 9 })
    #expect(mixed.breakdown == [.create(count: 2, title: "Suppliers", emoji: "🤝"), .add(count: 1, folderId: 5), .merge(fromId: 1, intoId: 2),
                                .add(count: 1, folderId: 4), .add(count: 1, folderId: 2)])
    #expect(mixed.count == 5 && mixed.movable.count == 4 && mixed.folderLevel == 1)
    #expect(mixed.chatIds == [104, 109, 102, 107, 108])
  }

  @Test func acceptAllSendsEachToItsFolderAndMovesOn() async {
    let s = await store()
    s.pick(["2:102", "4:107", "5:108"])
    await s.decide(s.reviewPicked, .accept)
    #expect(members(s, 5).contains(102) && members(s, 4).contains(107) && members(s, 2).contains(108))
    #expect(rows(s) == ["1:104", "3:0"] && s.reviewCount == 2)
    #expect(s.reviewSelection == "3:0" && s.reviewChosen.isEmpty, "the nearest remaining row, as Mail after archiving several")
    #expect(s.folderError == nil)
    await s.refresh()
    #expect(members(s, 5).contains(102) && members(s, 4).contains(107) && members(s, 2).contains(108) && rows(s) == ["1:104", "3:0"], "the server agrees")
  }

  @Test func theSelectionMovesToTheRowAfterTheLastOneDecided() async {
    let s = await store()
    s.pick(["1:104", "2:102"])
    await s.decide(s.reviewPicked, .dismiss)
    #expect(rows(s) == ["3:0", "4:107", "5:108"] && s.reviewSelection == "3:0")
  }

  @Test func aMixedSelectionIsAcceptedWhole() async {
    let s = await store()
    s.pick(Set(rows(s)))
    await s.decide(s.reviewPicked, .accept)
    #expect(rows(s).isEmpty && s.reviewCount == 0 && s.reviewSelection == nil)
    #expect(s.folders.contains { $0.title == "Suppliers" && $0.chatIds == [104, 109] }, "the new folder is made")
    #expect(!s.folders.contains { $0.id == 1 } && members(s, 2).contains(101), "the merge is done")
    #expect(members(s, 5).contains(102) && members(s, 4).contains(107) && members(s, 2).contains(108))
  }

  // MARK: optimistic, sent together, only the refused rolled back

  @Test func theChangeShowsAtOnceAndTheRequestsGoTogether() async {
    let b = Picky()
    let s = await store(b)
    s.pick(["2:102", "4:107", "5:108"])
    await b.hold()
    let picked = s.reviewPicked
    let batch = Task { await s.decide(picked, .accept) }
    // All three are with the server before it has answered any.
    await until("all three with the server") { await b.held == 3 }
    #expect(await b.held == 3)
    #expect(rows(s) == ["1:104", "3:0"] && s.reviewCount == 2 && s.reviewSelection == "3:0", "shown before the server answers")
    #expect(members(s, 5).contains(102) && members(s, 4).contains(107) && members(s, 2).contains(108))
    // The server's folders arriving meanwhile (it has decided nothing yet) do not bring the rows back.
    s.apply(.folders(try! await b.demo.folders()))
    #expect(rows(s) == ["1:104", "3:0"] && members(s, 2).contains(108))
    await b.release()
    await batch.value
    #expect(rows(s) == ["1:104", "3:0"] && s.folderError == nil)
    #expect(await b.calls.sorted() == ["accept 2:0", "accept 4:0", "accept 5:0"], "one request per row; a one-chat suggestion whole")
  }

  @Test func onlyTheRefusedOnesComeBack() async {
    let s = await store(Picky(refusedSuggestions: [4]))
    s.pick(["2:102", "4:107", "5:108"])
    await s.decide(s.reviewPicked, .accept)
    #expect(rows(s) == ["1:104", "3:0", "4:107"], "the refused row is back, the other two stay decided")
    #expect(s.reviewCount == 3)
    #expect(members(s, 5).contains(102) && members(s, 2).contains(108))
    #expect(!members(s, 4).contains(107), "the refused chat is out of the folder again")
    #expect(s.folderError == "Could not change 1 of 3 suggestions: Server error")
  }

  @Test func theRefusedOnesComeBackWhenTheServerCannotBeAskedAgain() async {
    let b = Picky(refusedSuggestions: [2, 4])
    let s = await store(b)
    await b.goOffline()
    s.pick(["2:102", "4:107", "5:108"])
    await s.decide(s.reviewPicked, .accept)
    #expect(rows(s) == ["1:104", "2:102", "3:0", "4:107"])
    #expect(members(s, 2).contains(108) && !members(s, 4).contains(107) && !members(s, 5).contains(102))
    #expect(s.folderError == "Could not change 2 of 3 suggestions: Server error")
  }

  @Test func oneRefusedRowSaysWhatTheServerSaid() async {
    let s = await store(Picky(refusedSuggestions: [3]))
    await s.decide(items(s, ["3:0"]), .accept)
    #expect(rows(s).contains("3:0") && s.folders.contains { $0.id == 1 } && s.folderError == "Server error")
  }

  // MARK: Dismiss

  @Test func dismissedChatsAreNotOfferedForThatFolderAgain() async {
    let s = await store(legacy: true)
    s.pick(["9:110", "9:111"])
    await s.decide(s.reviewPicked, .dismiss)
    #expect(!s.suggestions.contains { $0.id == 9 } && !members(s, 3).contains(110) && !members(s, 3).contains(111))
    #expect(s.reviewSelection == "5:108")
    await s.refresh()
    #expect(!s.suggestions.contains { $0.id == 9 })
    let again = await s.findSimilar(folderId: 3)
    #expect(!s.suggestions.filter { again.contains($0.id) }.contains { $0.chatIds.contains(110) || $0.chatIds.contains(111) })
  }

  // MARK: Move to Folder

  @Test func moveToFolderPutsTheChatsThereAndLeavesTheMergeSelected() async {
    let b = Picky()
    let s = await store(b)
    s.pick(Set(rows(s)))
    await s.decide(s.reviewPicked, .move(4))
    #expect([104, 109, 102, 107, 108].allSatisfy { members(s, 4).contains($0) })
    #expect(!members(s, 5).contains(102) && !members(s, 2).contains(108), "not where they were suggested")
    #expect(!s.folders.contains { $0.title == "Suppliers" }, "the new folder is not made")
    #expect(rows(s) == ["3:0"], "the merge is not about chats: it stays")
    #expect(s.reviewSelection == "3:0" && s.reviewPicked.map(\.id) == ["3:0"])
    // The owner's own choice, as Choose Another Folder records it: put there by hand, the suggestion dismissed; the
    // folder it was suggested for is Add.
    let calls = await b.calls
    #expect(Set(calls) == ["add 104 to 4", "add 109 to 4", "dismiss 1:0", "add 102 to 4", "dismiss 2:0", "accept 4:0", "add 108 to 4", "dismiss 5:0"])
    await s.refresh()
    #expect([104, 109, 102, 107, 108].allSatisfy { members(s, 4).contains($0) } && rows(s) == ["3:0"], "the server agrees")
    let again = await s.findSimilar(folderId: 2)
    #expect(!s.suggestions.filter { again.contains($0.id) }.contains { $0.chatIds.contains(108) },
            "the chats are not suggested for the folder the owner passed over")
  }

  @Test func movingToTheSuggestedFolderIsAccepting() async {
    let b = Picky()
    let s = await store(b)
    s.pick(["2:102", "5:108"])
    await s.decide(s.reviewPicked, .move(2))
    #expect(members(s, 2).contains(102) && members(s, 2).contains(108) && !members(s, 5).contains(102))
    #expect(rows(s) == ["1:104", "3:0", "4:107"] && s.reviewSelection == "4:107")
    #expect(Set(await b.calls) == ["add 102 to 2", "dismiss 2:0", "accept 5:0"])
  }

  @Test func aRefusedMoveComesBackAlone() async {
    let s = await store(Picky(refusedChats: [108]))
    s.pick(["1:104", "4:107", "5:108"])
    await s.decide(s.reviewPicked, .move(3))
    #expect(members(s, 3).contains(104) && members(s, 3).contains(109) && members(s, 3).contains(107) && !members(s, 3).contains(108))
    #expect(rows(s) == ["2:102", "3:0", "5:108"])
    #expect(s.folderError == "Could not change 1 of 3 suggestions: Server error")
  }

  // MARK: New Folder with These

  @Test func newFolderWithTheseTakesTheChatsThenFindsSimilar() async {
    let s = await store()
    s.pick(["2:102", "3:0", "4:107"])
    let f = await s.newFolder(title: "Money", emoji: "💸", for: s.reviewPicked)
    #expect(f.map { "\($0.emoji) \($0.title) \($0.chatIds)" } == "💸 Money [102, 107]")
    #expect(!s.suggestions.contains { $0.id == 2 } && !s.suggestions.contains { $0.id == 4 }, "their suggestions are answered")
    #expect(rows(s).contains("3:0"), "the merge stays")
    #expect(!members(s, 5).contains(102) && !members(s, 4).contains(107))
    guard case .found(let n)? = s.similarSearch?.state else { Issue.record("no search result"); return }
    #expect(n > 0)
    let similar = s.reviewItems.prefix(n)
    #expect(similar.allSatisfy { $0.suggestion.source == "similar" && $0.folderId == f?.id })
    #expect(s.reviewSelection == similar.first?.id && s.reviewPicked.count == 1, "the finds come up first, selected, to step through")
    await s.refresh()
    #expect(members(s, f!.id) == [102, 107])
    let again = await s.findSimilar(folderId: 4)
    #expect(!s.suggestions.filter { again.contains($0.id) }.contains { $0.chatIds.contains(107) })
  }

  @Test func aNewFolderTheServerRefusesLeavesTheSuggestions() async {
    let s = await store(Picky(refusesNewFolders: true))
    s.pick(["2:102", "4:107"])
    let f = await s.newFolder(title: "Money", emoji: "💸", for: s.reviewPicked)
    #expect(f == nil && rows(s) == ["1:104", "2:102", "3:0", "4:107", "5:108"] && s.folderError != nil)
    #expect(!s.folders.contains { $0.title == "Money" })
  }

  // MARK: drag onto a folder

  @Test func aDroppedRowGoesToThatFolderAndItsSuggestionIsAnswered() async {
    let b = Picky()
    let s = await store(b)
    let row = items(s, ["5:108"])[0]
    #expect(row.dragURL?.absoluteString == "suslik://chat/108?suggestion=5")
    #expect(SuggestionItem.rowId(dragged: row.dragURL!) == "5:108" && SuggestionItem.rowId(dragged: URL(string: "suslik://chat/108")!) == nil)
    #expect(items(s, ["3:0"])[0].dragURL == nil, "a merge has no chat to drag")
    #expect(await s.drop([row.dragURL!], onFolder: 4))
    #expect(members(s, 4).contains(108) && !members(s, 2).contains(108))
    #expect(rows(s) == ["1:104", "2:102", "3:0", "4:107"], "only that chat's row is answered")
    #expect(await b.calls == ["add 108 to 4", "dismiss 5:0"], "as Choose Another Folder")
    // On the folder it was suggested for: Add.
    #expect(await s.drop([items(s, ["4:107"])[0].dragURL!], onFolder: 4))
    #expect(members(s, 4).contains(107) && rows(s) == ["1:104", "2:102", "3:0"])
    #expect(await b.calls.last == "accept 4:0")
    await s.refresh()
    #expect(members(s, 4).contains(108) && members(s, 4).contains(107) && rows(s) == ["1:104", "2:102", "3:0"])
  }

  @Test func draggingOneOfSeveralSelectedRowsTakesThemAll() async {
    let s = await store()
    s.pick(["1:104", "2:102", "3:0"])
    #expect(await s.drop([items(s, ["2:102"])[0].dragURL!], onFolder: 3))
    #expect(members(s, 3).contains(104) && members(s, 3).contains(109) && members(s, 3).contains(102))
    #expect(rows(s) == ["3:0", "4:107", "5:108"] && s.reviewSelection == "3:0", "the merge has no chat: it stays")
    // A row that is not one of the selected ones goes alone, and the selection stays.
    s.pick(["3:0", "5:108"])
    #expect(await s.drop([items(s, ["4:107"])[0].dragURL!], onFolder: 6))
    #expect(members(s, 6).contains(107) && !members(s, 6).contains(108))
    #expect(rows(s) == ["3:0", "5:108"] && s.reviewPicked.map(\.id) == ["3:0", "5:108"])
  }

  @Test func aChatFromTheChatListIsSimplyAdded() async {
    let s = await store()
    #expect(await s.drop([URL(string: "suslik://chat/103")!], onFolder: 4))
    #expect(members(s, 4).contains(103) && rows(s).count == 5)
    #expect(await s.drop([URL(string: "https://example.com")!], onFolder: 4) == false)
    #expect(await s.drop([URL(string: "suslik://chat/103")!], onFolder: 999) == false)
  }
}
