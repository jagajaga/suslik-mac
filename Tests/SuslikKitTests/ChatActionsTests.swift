import Foundation
import Testing
@testable import SuslikKit

@MainActor @Suite struct ChatActionsTests {
  func store() -> Store {
    Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
  }

  /// A backend that refuses every chat change (to see the optimistic copy put back), or only those of [only].
  actor Refusing: Backend {
    let demo = DemoBackend(wordDelay: 0)
    let only: Set<Int64>?
    init(only: Set<Int64>? = nil) { self.only = only }
    private func allows(_ chatId: Int64) -> Bool { only.map { !$0.contains(chatId) } ?? false }
    func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session { try await demo.login(username: username, password: password, totp: totp, deviceName: deviceName) }
    func chats() async throws -> [Chat] { try await demo.chats() }
    func folders() async throws -> FolderView { try await demo.folders() }
    func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder { throw GatewayError(status: 500, message: "no") }
    func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder { throw GatewayError(status: 500, message: "no") }
    func deleteFolder(id: Int64) async throws { throw GatewayError(status: 500, message: "no") }
    func reorderFolders(ids: [Int64]) async throws -> FolderView { throw GatewayError(status: 500, message: "no") }
    func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder { throw GatewayError(status: 500, message: "no") }
    func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder { throw GatewayError(status: 500, message: "no") }
    func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView { throw GatewayError(status: 500, message: "no") }
    func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, before: before, limit: limit) }
    func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, after: after, limit: limit) }
    func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message { throw GatewayError(status: 0, message: "offline") }
    func createChat(title: String?) async throws -> Chat { throw GatewayError(status: 500, message: "no") }
    func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat {
      if allows(chatId) { return try await demo.updateChat(chatId: chatId, patch: patch) }
      throw GatewayError(status: 500, message: "Server error")
    }
    func deleteChat(chatId: Int64) async throws {
      if allows(chatId) { return try await demo.deleteChat(chatId: chatId) }
      throw GatewayError(status: 500, message: "Server error")
    }
    func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] { [] }
    func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] { throw GatewayError(status: 500, message: "Server error") }
    func markRead(chatId: Int64, messageId: Int64) async throws {
      if only?.contains(chatId) == true { throw GatewayError(status: 500, message: "Server error") }
      if only != nil { try await demo.markRead(chatId: chatId, messageId: messageId) }
    }
    func upload(fileURL: URL, mimeType: String) async throws -> SuslikKit.Attachment { throw GatewayError(status: 500, message: "no") }
    func fileData(fileId: String) async throws -> Data { Data() }
    func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { throw GatewayError(status: 500, message: "no") }
    func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { throw GatewayError(status: 500, message: "no") }
    func favourites(limit: Int) async throws -> [Favourite] { [] }
    func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) { ([], nil) }
    func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { throw GatewayError(status: 500, message: "no") }
    func dossier(pid: String) async throws -> PersonDossier { try await demo.dossier(pid: pid) }
    func meeting(id: String) async throws -> MeetingDetail { try await demo.meeting(id: id) }
    nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> { AsyncThrowingStream { _ in } }
  }

  @Test func theDemoHasAnArchivedAPinnedAndAnUnreadTelegramChat() async {
    let s = store()
    await s.refresh()
    #expect(s.archived.map(\.id) == [106])
    #expect(!s.chats.contains { $0.id == 106 })
    #expect(s.chats.first?.id == 101 && s.chats.first?.pinned == true)
    let tg = s.chat(107)
    #expect(tg?.isTelegram == true && tg?.unreadCount == 2 && tg?.lastReadId == 2)
    await s.open(107)
    let msgs = s.messages[107] ?? []
    #expect(Timeline.firstUnread(msgs, after: 2) == 3)
    let days = Timeline.entries(msgs, firstUnread: 3).compactMap(\.day)
    #expect(days == ["Yesterday", "Today"])
  }

  @Test func actionsShowAtOnceAndStick() async {
    let s = store()
    await s.refresh()
    let pin = Task { await s.setPinned(104, true) }
    for _ in 0..<20 where s.chat(104)?.pinned != true { await Task.yield() }
    #expect(s.chat(104)?.pinned == true)
    await pin.value
    #expect(s.chats.prefix(2).map(\.id).contains(104))
    await s.setMuted(104, true)
    await s.rename(104, to: "  Funds  ")
    #expect(s.chat(104)?.muted == true && s.chat(104)?.title == "Funds")
    await s.setArchived(104, true)
    #expect(s.archived.contains { $0.id == 104 } && !s.chats.contains { $0.id == 104 })
    await s.setArchived(104, false)
    #expect(s.chats.contains { $0.id == 104 } && !s.archived.contains { $0.id == 104 })
    await s.setUnread(104, true)
    #expect(s.chat(104)?.markedUnread == true && s.unreadChats.contains { $0.id == 104 })
    await s.setUnread(104, false)
    #expect(s.chat(104)?.markedUnread == false)
    // The server's copy agrees after a fresh fetch.
    await s.refresh()
    let c = s.chat(104)
    #expect(c?.pinned == true && c?.muted == true && c?.title == "Funds" && c?.archived == false)
  }

  @Test func aRefusedChangeIsPutBack() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: Refusing(), outbox: Outbox(url: nil))
    await s.refresh()
    await s.setArchived(102, true)
    #expect(s.chats.contains { $0.id == 102 } && s.chat(102)?.archived == false)
    #expect(s.lastError == "Server error")
    await s.deleteChat(103)
    #expect(s.chat(103) != nil)
  }

  // MARK: several chats at once (feature: chats.multiselect)

  @Test func aSelectionChangesTogetherAtOnceAndSticks() async {
    let s = store()
    await s.refresh()
    let ids: [Int64] = [102, 103, 104]
    let pin = Task { await s.setPinned(ids, true) }
    // Optimistic: every one pinned before the server has answered.
    for _ in 0..<20 where !ids.allSatisfy({ s.chat($0)?.pinned == true }) { await Task.yield() }
    #expect(ids.allSatisfy { s.chat($0)?.pinned == true })
    await pin.value
    await s.setMuted(ids, true)
    await s.setUnread(ids, true)
    #expect(ids.allSatisfy { s.chat($0)?.muted == true && s.chat($0)?.markedUnread == true })
    await s.setUnread(ids, false)
    #expect(ids.allSatisfy { s.chat($0).map { $0.unreadCount == 0 && !$0.markedUnread } == true })
    await s.setArchived(ids, true)
    #expect(ids.allSatisfy { id in s.archived.contains { $0.id == id } && !s.chats.contains { $0.id == id } })
    await s.refresh()
    #expect(ids.allSatisfy { s.chat($0).map { $0.pinned && $0.muted && $0.archived } == true })
    #expect(s.lastError == nil)
  }

  @Test func theUnreadTelegramChatIsReadWithTheOthers() async {
    let s = store()
    await s.refresh()
    #expect(s.chat(107)?.unreadCount == 2)
    await s.setUnread([105, 107], false)
    #expect(s.chat(107)?.unreadCount == 0)
    await s.refresh()
    #expect(s.chat(107)?.unreadCount == 0)
  }

  @Test func onlyTheChatsTheServerRefusesArePutBack() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: Refusing(only: [103]), outbox: Outbox(url: nil))
    await s.refresh()
    await s.setMuted([102, 103, 104], true)
    #expect(s.chat(102)?.muted == true && s.chat(104)?.muted == true)
    #expect(s.chat(103)?.muted == false)
    #expect(s.lastError == "Could not change 1 of 3 chats: Server error")
  }

  @Test func aRefusedReadIsUnreadAgain() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: Refusing(only: [107]), outbox: Outbox(url: nil))
    await s.refresh()
    await s.setUnread([104], true)
    await s.setUnread([104, 107], false)
    #expect(s.chat(104)?.markedUnread == false)
    #expect(s.chat(107)?.unreadCount == 2)
    #expect(s.lastError == "Could not mark 1 of 2 chats as read")
  }

  @Test func deletingSeveralChatsPutsBackOnlyTheRefusedOne() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: Refusing(only: [103]), outbox: Outbox(url: nil))
    await s.refresh(); await s.open(103)
    let held = s.messages[103]
    s.drafts.set(ChatDraft(text: "half"), for: 105)
    await s.deleteChats([103, 105])
    #expect(s.chat(105) == nil && s.drafts[105] == nil)
    #expect(s.chat(103) != nil && s.messages[103] == held)
    #expect(s.lastError == "Could not change 1 of 2 chats: Server error")
  }

  @Test func everyRefusedChangeOfASelectionIsPutBack() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: Refusing(), outbox: Outbox(url: nil))
    await s.refresh()
    await s.setArchived([102, 104], true)
    #expect([102, 104].allSatisfy { id in s.chats.contains { $0.id == id } && s.chat(id)?.archived == false })
    await s.deleteChats([102, 104])
    #expect(s.chat(102) != nil && s.chat(104) != nil)
  }

  @Test func aSelectionSaysWhatItsActionsDo() {
    let a = Chat(id: 1, title: "a", pinned: true)
    let b = Chat(id: 2, title: "b", unreadCount: 3)
    let sel = ChatSelection([a, b])
    #expect(sel.anyUnread && !sel.allPinned && !sel.allMuted && sel.canMerge)
    #expect(ChatSelection([a]).allPinned && !ChatSelection([a]).canMerge)
    #expect(!ChatSelection((1...11).map { Chat(id: Int64($0), title: "") }).canMerge)
    // After a delete or an archive the next chat below shows, or the one above at the end.
    #expect(ChatSelection.next(after: [2, 3], in: [1, 2, 3, 4]) == 4)
    #expect(ChatSelection.next(after: [3, 4], in: [1, 2, 3, 4]) == 2)
    #expect(ChatSelection.next(after: [1, 4], in: [1, 2, 3, 4]) == 3)
    #expect(ChatSelection.next(after: [1, 2], in: [1, 2]) == nil)
  }

  @Test func deletingAChatTakesItAndItsDraftAway() async {
    let s = store()
    await s.refresh()
    s.drafts.set(ChatDraft(text: "half"), for: 105)
    await s.deleteChat(105)
    #expect(s.chat(105) == nil && s.drafts[105] == nil)
    await s.refresh()
    #expect(s.chat(105) == nil)
  }

  @Test func deletingMessagesRemovesThemHereAndOnTheServer() async {
    let s = store()
    await s.refresh(); await s.open(101)
    await s.deleteMessages(chatId: 101, ids: [3, 4])
    #expect(s.messages[101]?.map(\.id) == [1, 2])
    #expect(s.chat(101)?.lastMessage?.id == 2)
    await s.reload(101)
    #expect(s.messages[101]?.map(\.id) == [1, 2])
    // A message still in the outbox is simply taken out of it.
    let p = PendingSend(chatId: 101, text: "oops")
    s.outbox.add(p)
    await s.deleteMessages(chatId: 101, ids: [PendingSend.localId(p.clientId)])
    #expect(s.outbox.pending(chatId: 101).isEmpty)
  }

  @Test func aRefusedMessageDeleteIsPutBack() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: Refusing(), outbox: Outbox(url: nil))
    await s.refresh(); await s.open(101)
    await s.deleteMessages(chatId: 101, ids: [2])
    #expect(s.messages[101]?.map(\.id) == [1, 2, 3, 4])
  }

  @Test func severalMessagesForwardInOrder() async {
    let s = store()
    await s.refresh(); await s.open(101)
    let picked = [s.messages[101]![2], s.messages[101]![0]]
    s.forward(picked, to: [105])
    for _ in 0..<100 where !s.outbox.all.isEmpty { try? await Task.sleep(nanoseconds: 20_000_000) }
    await s.open(105)
    let mine = s.messages[105]!.filter { $0.role == "user" }.suffix(2).map(\.text)
    #expect(mine == [picked[1].text, picked[0].text])
    #expect(Store.copyText(picked) == picked[1].text + "\n\n" + picked[0].text)
  }

  @Test func anUntouchedNewChatIsReusedAndSurvivesARefresh() async {
    let s = store()
    await s.refresh()
    let a = await s.newChat()
    let b = await s.newChat()
    #expect(a != nil && a?.id == b?.id)
    await s.refresh()
    #expect(s.chat(a!.id) != nil)
    s.drafts.set(ChatDraft(text: "hi"), for: a!.id)
    let c = await s.newChat()
    #expect(c?.id != a?.id)
  }

  @Test func searchFindsMessagesInAllChatsAndInOne() async throws {
    let s = store()
    let all = try await s.backend.search(query: "sample", chatId: nil, limit: 50)
    #expect(Set(all.map(\.chatId)) == [101, 107])
    let one = try await s.backend.search(query: "SAMPLE", chatId: 101, limit: 50)
    #expect(one.allSatisfy { $0.chatId == 101 } && !one.isEmpty)
  }

  @Test func findStepsFromTheNewestHit() async {
    let s = store()
    await s.refresh(); await s.open(101)
    let f = FindModel()
    f.query = "the"
    await f.run(chatId: 101, held: s.timeline(101), backend: s.backend)
    #expect(f.hits == [1, 2, 4])
    let newest = f.hits.last
    #expect(f.current == newest && f.label == "1 of \(f.hits.count)")
    f.step(-1)
    #expect(f.current == f.hits[f.hits.count - 2])
    f.step(1); f.step(1)
    #expect(f.current == f.hits.first)
    f.query = "zzz-nothing"
    await f.run(chatId: 101, held: s.timeline(101), backend: s.backend)
    #expect(f.current == nil && f.label == "No results")
  }
}

@Suite struct SearchParsingTests {
  @Test func parsesTheServersShape() throws {
    let json = ##"{"messages":[{"id":9,"chatId":3,"role":"assistant","text":"The **sample** plan","date":1794700000,"streaming":false,"clientId":null,"attachments":[]},{"id":2,"chatId":5,"role":"user","text":"sample?","date":1}]}"##
    let m = try Search.parse(Data(json.utf8))
    #expect(m.map(\.id) == [9, 2] && m.map(\.chatId) == [3, 5] && m[1].role == "user")
    #expect(try Search.parse(Data(#"{"messages":[]}"#.utf8)).isEmpty)
    #expect(try Search.parse(Data("{}".utf8)).isEmpty)
  }

  @Test func snippetsCutAroundTheMatch() {
    let long = String(repeating: "word ", count: 30) + "Golvik hotel" + String(repeating: " more", count: 30)
    let s = Search.snippet(long, query: "golvik", radius: 10)
    #expect(s.hasPrefix("…") && s.hasSuffix("…") && s.contains("Golvik hotel"))
    #expect(Search.snippet("**Bold** start", query: "bold") == "Bold start")
    #expect(Search.matches("Café", "cafe") && !Search.matches("x", " "))
  }
}

@Suite struct RecheckTests {
  func msg(_ id: Int64, _ text: String = "t", streaming: Bool = false, files: Int = 0) -> Message {
    var m = Message(id: id, chatId: 1, role: "assistant", text: text, date: 0, streaming: streaming)
    m.attachments = (0..<files).map { Attachment(fileId: "f\($0)") }
    return m
  }

  @Test func cursorGoesBackTwentyHeldMessages() {
    let held = (1...50).map { msg(Int64($0)) }
    #expect(Merge.recheckCursor(held) == 30)
    #expect(Merge.recheckCursor((1...5).map { msg(Int64($0)) }) == 0)
    #expect(Merge.recheckCursor([]) == 0)
    // A reply still streaming further back wins.
    var withStreaming = held
    withStreaming[9].streaming = true
    #expect(Merge.recheckCursor(withStreaming) == 9)
  }

  @Test func appliesWhatChangedAndDropsWhatIsGone() {
    let held = [msg(1), msg(2, "photos"), msg(3), msg(4)]
    let page = [msg(2, "photos", files: 7), msg(4), msg(5)]
    let out = Merge.recheck(page, held: held, after: 1, upTo: 4, complete: true)
    #expect(out.map(\.id) == [1, 2, 4, 5])
    #expect(out[1].attachments.count == 7)
    // An incomplete page says nothing about what is missing from it.
    #expect(Merge.recheck([msg(2)], held: held, after: 1, upTo: 4, complete: false).map(\.id) == [1, 2, 3, 4])
  }
}

@MainActor @Suite struct DraftTests {
  @Test func draftsSurviveARestart() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID()).json")
    let d = Drafts(url: url)
    let file = URL(fileURLWithPath: "/tmp/plan.pdf")
    d.set(ChatDraft(text: "Half a thought", files: [file], replyTo: 4, replyQuote: "sample"), for: 101)
    d.set(ChatDraft(text: "   "), for: 102)
    let again = Drafts(url: url)
    #expect(again[101] == ChatDraft(text: "Half a thought", files: [file], replyTo: 4, replyQuote: "sample"))
    #expect(again[102] == nil)
    again.remove(101)
    #expect(Drafts(url: url)[101] == nil)
  }

  @Test func previewSaysWhatIsInIt() {
    #expect(ChatDraft(text: "**Ask** Jan").preview == "Ask Jan")
    #expect(ChatDraft(files: [URL(fileURLWithPath: "/a/b.png")]).preview == "b.png")
    #expect(ChatDraft(replyTo: 3).preview == "Reply" && !ChatDraft(replyTo: 3).isEmpty)
  }
}

@Suite struct TimelineTests {
  @Test func labelsDaysLikeMessages() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/London")!
    let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12))!
    let t = now.timeIntervalSince1970
    let gb = Locale(identifier: "en_GB")
    #expect(Timeline.dayLabel(t - 3_600, now: now, calendar: cal, locale: gb) == "Today")
    #expect(Timeline.dayLabel(t - 86_400, now: now, calendar: cal, locale: gb) == "Yesterday")
    #expect(Timeline.dayLabel(t - 6 * 86_400, now: now, calendar: cal, locale: gb) == "Tue 10 Nov")
    #expect(Timeline.dayLabel(t - 365 * 86_400, now: now, calendar: cal, locale: gb).contains("2025"))
  }

  @Test func oneDayLineAPerDayAndTheUnreadLineOnce() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "UTC")!
    let now = cal.date(from: DateComponents(year: 2026, month: 11, day: 16, hour: 12))!
    let t = now.timeIntervalSince1970
    let ms = [Message(id: 1, chatId: 1, role: "user", text: "a", date: t - 90_000), Message(id: 2, chatId: 1, role: "assistant", text: "b", date: t - 89_000),
              Message(id: 3, chatId: 1, role: "assistant", text: "c", date: t - 100), Message(id: 4, chatId: 1, role: "assistant", text: "d", date: t)]
    let e = Timeline.entries(ms, firstUnread: Timeline.firstUnread(ms, after: 2), now: now, calendar: cal)
    #expect(e.map(\.day) == ["Yesterday", nil, "Today", nil])
    #expect(e.map(\.unread) == [false, false, true, false])
    #expect(Timeline.firstUnread(ms, after: 4) == nil)
  }
}
