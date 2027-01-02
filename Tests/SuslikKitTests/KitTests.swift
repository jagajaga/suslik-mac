import Foundation
import Testing
@testable import SuslikKit

@Suite struct MarkdownTests {
  @Test func splitsBlocks() {
    let md = "# Title\n\nHello **world**\n\n- one\n- two\n\n1. a\n2. b\n\n> quoted\n\n```swift\nlet x = 1\n```\n\n---"
    let b = Markdown.blocks(md)
    #expect(b == [.heading(level: 1, text: "Title"), .paragraph("Hello **world**"), .bullet(items: ["one", "two"]),
                  .numbered(start: 1, items: ["a", "b"]), .quote("quoted"), .code(language: "swift", text: "let x = 1"), .rule])
  }

  @Test func unclosedFenceKeepsTheCode() {
    #expect(Markdown.blocks("```\nhalf streamed") == [.code(language: "", text: "half streamed")])
  }

  @Test func previewIsOneLine() {
    #expect(Markdown.preview("## Where it stands\n\n- **Team:** in") == "Where it stands - Team: in")
  }
}

@Suite struct ModelTests {
  @Test func decodesChatLeniently() throws {
    let json = ##"{"id":7,"title":"Trip","unreadCount":2,"avatar":{"emoji":"✈️","color":"#21A0A0","fileId":null},"extra":1}"##
    let c = try JSONDecoder().decode(Chat.self, from: Data(json.utf8))
    #expect(c.id == 7 && c.unreadCount == 2 && c.avatar.emoji == "✈️" && c.avatar.fileId == nil && !c.pinned)
  }

  @Test func decodesEvents() {
    let m = LiveEvent.decode(Data(#"{"type":"message","message":{"id":3,"chatId":9,"role":"assistant","text":"Hi","streaming":true}}"#.utf8))
    guard case .message(let msg) = m else { Issue.record("not a message"); return }
    #expect(msg.chatId == 9 && msg.streaming && msg.fromBot)
    #expect(LiveEvent.decode(Data(#"{"type":"typing","chatId":9,"active":true}"#.utf8)) == .typing(chatId: 9, active: true))
    #expect(LiveEvent.decode(Data(#"{"type":"whatever"}"#.utf8)) == .unknown("whatever"))
  }
}

@Suite struct MergeTests {
  func msg(_ id: Int64, _ text: String, streaming: Bool = false, files: Int = 0) -> Message {
    var m = Message(id: id, chatId: 1, role: "assistant", text: text, date: 0, streaming: streaming)
    m.attachments = (0..<files).map { Attachment(fileId: "f\($0)") }
    return m
  }

  @Test func staleStreamingPrefixIsIgnored() {
    #expect(Merge.stale(held: msg(5, "hello world"), incoming: msg(5, "hello", streaming: true)))
    #expect(!Merge.stale(held: msg(5, "hello", streaming: true), incoming: msg(5, "hello world", streaming: true)))
  }

  @Test func aFetchFromBeforeTheFileDoesNotTakeItAway() {
    #expect(Merge.stale(held: msg(27, "PDF", files: 1), incoming: msg(27, "PDF")))
    #expect(!Merge.stale(held: msg(27, "PDF"), incoming: msg(27, "PDF", files: 1)))
  }

  @Test func applyKeepsOrder() {
    let out = Merge.apply([msg(3, "c"), msg(1, "a2")], to: [msg(1, "a"), msg(2, "b")])
    #expect(out.map(\.id) == [1, 2, 3] && out[0].text == "a2")
  }

  @Test func cursorStopsBelowStreaming() {
    #expect(Merge.cursor([msg(1, "a"), msg(2, "b", streaming: true), msg(3, "c")]) == 1)
    #expect(Merge.cursor([msg(1, "a"), msg(4, "d")]) == 4)
  }
}

@Suite struct OutboxTests {
  @Test func oneNextPerChatOldestFirst() {
    let o = Outbox(url: nil)
    o.add(PendingSend(chatId: 1, text: "b", createdAt: 2))
    o.add(PendingSend(chatId: 1, text: "a", createdAt: 1))
    o.add(PendingSend(chatId: 2, text: "c", createdAt: 3))
    #expect(o.nextPerChat().map(\.text) == ["a", "c"])
  }

  @Test func persistsAcrossLaunches() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("outbox-\(UUID()).json")
    let o = Outbox(url: url)
    let p = PendingSend(chatId: 4, text: "offline")
    o.add(p)
    #expect(Outbox(url: url).all.map(\.clientId) == [p.clientId])
    #expect(PendingSend.localId(p.clientId) == PendingSend.localId(p.clientId) && PendingSend.localId(p.clientId) < 0)
  }
}

@Suite struct StoreTests {
  @MainActor @Test func demoTurnStreamsAReply() async throws {
    let backend = DemoBackend(wordDelay: 0)
    let store = Store(session: Session(server: "demo", token: "t", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    store.start()
    await until("the first chat list") { !store.chats.isEmpty }
    #expect(store.chats.count == 11)  // incl. Sample budget (messages), How things work (drawings), one made from two others (sections), Vexley notes (background work), Supplier shortlist (workspace links)
    await store.open(101)
    store.send(chatId: 101, text: "ping")
    await until("the whole reply") { store.messages[101]?.contains { $0.fromBot && $0.text.contains("ping") && !$0.streaming } ?? false }
    #expect(store.messages[101]?.contains { $0.fromBot && $0.text.contains("ping") && !$0.streaming } == true)
    #expect(store.outbox.all.isEmpty)
  }
}

@Suite struct CardTests {
  @Test func decodesAnsweredChecklist() throws {
    let json = ##"{"id":"c1","kind":"checklist","title":"Archive?","items":[{"id":"a","label":"A","checked":true},{"id":"b","label":"B"}],"submit":"Archive","maxSelect":1,"state":"answered","answer":{"action":"submit","selected":["a"],"summary":"✓ Archive 1 of 2","at":1,"via":"telegram"}}"##
    let c = try JSONDecoder().decode(Card.self, from: Data(json.utf8))
    #expect(!c.isOpen && c.items.count == 2 && c.suggested == ["a"] && c.answer?.via == "telegram" && c.submitLabel == "Archive")
  }

  /// Cards the gateway closed (jagajaga/suslik#27): done another way, or replaced by a newer card. They come with an
  /// answer-shaped `answer`, so the app shows them frozen without knowing the new states: "✓ Sent", "✕ Replaced…".
  static let closedDone = ##"{"id":"c_0a0b0c0d0e0f","kind":"buttons","title":"Email to Rowan","text":"Hi Rowan,\n\nThursday at 10:00 works.","danger":false,"options":[{"id":"send","label":"Send","style":"primary"},{"id":"edit","label":"Edit","style":"default"}],"state":"done","answer":{"action":"closed","closed":"done","summary":"Sent","at":1796363461,"via":"bot"}}"##
  static let closedReplaced = ##"{"id":"c_1a1b1c1d1e1f","kind":"buttons","title":"Email to Rowan","text":"Hi Rowan,\n\nThursday at 10:00 works.","danger":false,"options":[{"id":"send","label":"Send","style":"primary"},{"id":"edit","label":"Edit","style":"default"}],"state":"replaced","answer":{"action":"cancel","closed":"replaced","summary":"Replaced by a newer card","at":1796363461,"via":"bot","replacedBy":"c_2a2b2c2d2e2f"}}"##

  @Test func aCardTheGatewayClosedIsFrozenWithItsLine() throws {
    let done = try JSONDecoder().decode(Card.self, from: Data(Self.closedDone.utf8))
    let replaced = try JSONDecoder().decode(Card.self, from: Data(Self.closedReplaced.utf8))
    let open = try JSONDecoder().decode(Card.self, from: Data(Self.closedDone.replacingOccurrences(of: #""state":"done""#, with: #""state":"open""#)
      .replacing(#/,"answer":\{[^}]*\}/#, with: "").utf8))
    #expect(open.isOpen, "the same card, open, takes a tap")
    #expect(!done.isOpen && !replaced.isOpen)
    let d = try #require(done.answer), r = try #require(replaced.answer)
    #expect(!CardAnswerLine.cancelled(d) && CardAnswerLine.text(d) == "Sent")
    #expect(CardAnswerLine.cancelled(r) && CardAnswerLine.text(r) == "Replaced by a newer card")
  }

  @Test func checksRepliesLikeTheServer() {
    var list = Card(id: "c", kind: "checklist", title: "t", items: [CardItem(id: "a", label: "A"), CardItem(id: "b", label: "B")], submit: "Archive")
    list.maxSelect = 1
    #expect(list.problem(with: CardReply(action: "submit", selected: ["a", "b"])) == "Pick at most 1")
    #expect(list.problem(with: CardReply(action: "submit", selected: ["a"])) == nil)
    #expect(CardReply(action: "submit", selected: ["a"]).summary(for: list) == "✓ Archive 1 of 2")
    let form = Card(id: "f", kind: "form", title: "t", fields: [CardField(id: "n", type: "text", label: "Name", required: true)])
    #expect(form.problem(with: CardReply(action: "submit", values: ["n": .string("  ")])) == "Name is needed")
    #expect(form.problem(with: CardReply(action: "cancel")) == nil)
    #expect(CardReply(action: "cancel").summary(for: form) == "✕ Cancel")
  }

  @Test func sendsOnlyWhatTheKindTakes() {
    let list = Card(id: "c", kind: "checklist", title: "t", items: [CardItem(id: "a", label: "A")])
    #expect(CardReply(action: "submit", selected: []).json(for: list)["selected"] as? [String] == [])
    let buttons = Card(id: "b", kind: "buttons", title: "t", options: [CardOption(id: "y", label: "Yes")])
    let j = CardReply(action: "option", option: "y").json(for: buttons)
    #expect(j["option"] as? String == "y" && j["selected"] == nil && j["values"] == nil)
  }
}

@MainActor @Suite struct StepTwoTests {
  func store() -> Store {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    return Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                 backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: dir.appendingPathComponent("outbox.json")))
  }

  @Test func answeringACardFreezesItAndPostsTheAnswer() async {
    let s = store()
    await s.refresh(); await s.open(103)
    let card = s.messages[103]!.first!.card!
    #expect(await s.answer(card: card, in: 103, with: CardReply(action: "submit", selected: ["m1", "m2"])) == nil)
    #expect(s.messages[103]!.first!.card?.isOpen == false)
    #expect(s.messages[103]!.contains { $0.role == "user" && $0.text == "✓ Archive 2 of 5" })
  }

  @Test func favouritesFollowTheStar() async {
    let s = store()
    await s.refresh(); await s.open(102)
    await s.loadFavourites()
    let before = s.favourites.count
    await s.setFavourite(s.messages[102]!.last!, true)
    #expect(s.favourites.count == before + 1 && s.favourites.first?.chatId == 102)
    #expect(s.messages[102]!.last!.favourite)
  }

  @Test func forwardSendsTextAndFilesToEachChat() async {
    let s = store()
    await s.refresh(); await s.open(102)
    let m = s.messages[102]!.last!
    s.forward(m, to: [104, 105])
    await until("both forwards sent") { s.outbox.all.isEmpty }
    await s.open(104); await s.open(105)
    for id in [Int64(104), 105] {
      #expect(s.messages[id]!.contains { $0.role == "user" && $0.text == m.text && $0.attachments.map(\.fileId) == ["demo-photo", "demo-plan"] })
    }
  }

  @Test func mergingTheSameChatsTwiceGivesOneChat() async {
    let s = store()
    await s.refresh()
    let a = await s.merge([101, 102, 103])
    let b = await s.merge([103, 102, 101])
    #expect(a != nil && a?.id == b?.id && a?.sourceChatIds == [101, 102, 103])
    #expect(a?.title == "Chat A, items and notes + Trip to Golvik + 1 more")
  }

  @Test func filesFilterByKindAndChat() async {
    let f = FilesModel(backend: DemoBackend(wordDelay: 0))
    await f.reload()
    #expect(Set(f.items.map(\.name)) == ["harbour-lofts.png", "golvik-plan.png", "itinerary.md", "list-1.csv", "voice.ogg"])
    f.filters.types = [.image]
    #expect(Set(f.items.map(\.name)) == ["harbour-lofts.png", "golvik-plan.png"])
    f.filters.types = []; f.chatId = 104
    #expect(f.items.map(\.name) == ["list-1.csv"])
    // The demo's search finds a text file by what it says (feature: files.sort_search).
    f.chatId = nil; f.query = "tram"
    #expect(f.items.isEmpty)
    await f.search()
    #expect(f.items.map(\.name) == ["itinerary.md"] && f.rows.first?.snippet.contains("tram") == true)
    #expect(String(decoding: DemoFiles.data("demo-list"), as: UTF8.self).hasPrefix("id,name"))
    #expect(DemoFiles.data("demo-photo").starts(with: [0x89, 0x50, 0x4E, 0x47]))
  }
}

@MainActor @Suite struct StepFourTests {
  @Test func readsLinks() {
    #expect(SuslikLink(URL(string: "suslik://person/p_marcus")!) == .person("p_marcus"))
    #expect(SuslikLink(URL(string: "suslik://meeting/rec%201")!) == .meeting("rec 1"))
    #expect(SuslikLink(URL(string: "suslik://chat/42")!) == .chat(42))
    #expect(SuslikLink(URL(string: "https://example.com/person/x")!) == nil)
  }

  @Test func parsesAMeetingLikeTheAndroidApp() throws {
    let json = ##"{"id":"r1","meeting_start":"2026-10-29T15:15:00","duration_s":600,"summary":{"title":"Sync","description":"D","key_points":["a",{"name":"b"}],"decisions":[],"action_items":[{"task":"t","owner":"o","due":"Fri"},"plain"]},"speakers":[{"speaker":0,"label":"Me","person":"owner"},{"speaker":1,"label":"Jan","named":true}],"turns":[{"speaker":0,"start":0,"end":10},{"speaker":1,"start":10,"end":14},{"speaker":0,"start":14,"end":20}],"place":{"label":"Office"}}"##
    let m = try MeetingDetail.parse(Data(json.utf8))
    #expect(m.title == "Sync" && m.keyPoints == ["a", "b"] && m.actions.map(\.task) == ["t", "plain"] && m.place == "Office")
    #expect(m.speakers.first?.owner == true && m.talk[0] == 16 && m.talk[1] == 4 && m.start != nil)
  }

  @Test func decodesADossier() throws {
    let json = ##"{"pid":"p1","name":"Jan","status":"ready","contacts":[{"kind":"email","value":"j@x.io","label":null,"ref":null}],"counts":{"meetings":2},"dossier":{"summary":"S","facts":[{"text":"F","sources":["S1"]}],"topics":[],"threads":[{"text":"T","sources":["S1"],"who":"them"}],"lastContact":{"date":"2026-11-01","kind":"meeting","about":"A","sources":["S1"]}},"sources":[{"id":"S1","kind":"note","title":"People/Jan","date":null,"ref":null}]}"##
    let d = try JSONDecoder().decode(PersonDossier.self, from: Data(json.utf8))
    #expect(d.dossier?.facts.first?.text == "F" && d.dossier?.threads.first?.who == "them" && d.source("S1")?.title == "People/Jan")
    #expect(d.dossier?.lastContact?.date == "2026-11-01" && d.counts["meetings"] == 2)
  }

  @Test func upTakesBackAWaitingMessageButCopiesASentOne() async {
    let s = StepTwoTests().store()
    await s.refresh(); await s.open(101)
    #expect(s.takeBackLast(101).map { $0.takenBack } == false)
    #expect(s.takeBackLast(101)?.text == "Yes, and keep it short.")
    s.outbox.add(PendingSend(chatId: 101, text: "typo", fileIds: [], replyTo: nil))
    let r = s.takeBackLast(101)
    #expect(r?.text == "typo" && r?.takenBack == true && s.outbox.pending(chatId: 101).isEmpty)
  }
}

@MainActor @Suite struct ShareInTests {
  @Test func sharedFilesOpenANewChatWithThemWaitingInItsComposer() async throws {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh()
    let before = s.chats.count
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).png")
    try Data("png".utf8).write(to: tmp)
    let c = try #require(await s.shareIntoNewChat(files: [tmp], text: "look"))
    #expect(s.chats.count == before + 1)
    let waiting = try #require(s.incoming[c.id])
    #expect(waiting.text == "look")
    #expect(waiting.files.map(\.lastPathComponent) == [tmp.lastPathComponent])
    // A copy of its own: the original (a screenshot's temporary file) may go before Send.
    try FileManager.default.removeItem(at: tmp)
    #expect(FileManager.default.fileExists(atPath: waiting.files[0].path))
  }
}

@MainActor @Suite struct TextCommentTests {
  @Test func theBubbleAndThePromptAreAndroidsWordForWord() {
    let a = TextComment(chatId: 1, messageId: 5, quote: "Orange: what *Charles* said\nhe wants", text: "make it bigger", messageDate: 1_794_700_000, fromBot: true)
    let b = TextComment(chatId: 1, messageId: 6, quote: "my words", text: "ok", messageDate: 0, fromBot: false)
    #expect(TextComment.displayText([a, b], note: " thanks ") == "1. *«Orange: what \\*Charles\\* said he wants»* → make it bigger\n2. *«my words»* → ok\n\nthanks")
    let p = TextComment.prompt([a, b], note: "thanks", zone: TimeZone(identifier: "America/New_York")!)
    #expect(p.hasPrefix("[Suslik text comments] The owner selected 2 fragments of this chat and commented on each. Answer every comment, under its number, in one reply; do not skip any."))
    #expect(p.contains("Comment 1, on your message of 14 Nov 2026 18:46 UTC-05:00.\nFragment:\n> Orange: what *Charles* said\n> he wants\nHis comment: make it bigger"))
    #expect(p.contains("Comment 2, on the owner's own message.\nFragment:\n> my words\nHis comment: ok"))
    #expect(p.hasSuffix("His overall note: thanks"))
  }

  @Test func pendingCommentsGoWithTheNextSendAsOneMessage() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh(); await s.open(101)
    for c in s.comments[101] ?? [] { s.removeComment(c) }
    s.addComment(TextComment(chatId: 101, messageId: 1, quote: "sample", text: "why?", messageDate: 0, fromBot: true))
    s.send(chatId: 101, text: "")
    await until("the comments sent") { s.messages[101]?.contains { $0.role == "user" && $0.text.hasPrefix("1. *«sample") } ?? false }
    #expect(s.comments[101] == nil)
    #expect(s.messages[101]!.contains { $0.role == "user" && $0.text == "1. *«sample»* → why?" })
  }
}

/// A backend whose folder calls all fail (the server says no): the store's optimistic change must go back.
actor RefusingFolders: Backend {
  let demo = DemoBackend(wordDelay: 0)
  var refused = 0
  func no() throws -> Never { refused += 1; throw GatewayError(status: 400, message: "No") }
  func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session { try await demo.login(username: username, password: password, totp: totp, deviceName: deviceName) }
  func chats() async throws -> [Chat] { try await demo.chats() }
  func folders() async throws -> FolderView { try await demo.folders() }
  func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder { try no() }
  func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder { try no() }
  func deleteFolder(id: Int64) async throws { try no() }
  func reorderFolders(ids: [Int64]) async throws -> FolderView { try no() }
  func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder { try no() }
  func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder { try no() }
  func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView { try no() }
  func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, before: before, limit: limit) }
  func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, after: after, limit: limit) }
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message { try no() }
  func createChat(title: String?) async throws -> Chat { try no() }
  func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat { try no() }
  func deleteChat(chatId: Int64) async throws { try no() }
  func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] { [] }
  func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] { try no() }
  func markRead(chatId: Int64, messageId: Int64) async throws {}
  func upload(fileURL: URL, mimeType: String) async throws -> SuslikKit.Attachment { try no() }
  func fileData(fileId: String) async throws -> Data { try no() }
  func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { try no() }
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { try no() }
  func favourites(limit: Int) async throws -> [Favourite] { [] }
  func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) { ([], nil) }
  func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { try no() }
  func dossier(pid: String) async throws -> PersonDossier { try no() }
  func meeting(id: String) async throws -> MeetingDetail { try no() }
  nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> { AsyncThrowingStream { _ in } }
}

@MainActor @Suite struct FolderTests {
  func store(_ backend: Backend = DemoBackend(wordDelay: 0)) -> Store {
    Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
  }
  func ids(_ s: Store) -> [Int64] { s.folders.map(\.id) }

  @Test func decodesTheFoldersEventWithSuggestions() {
    let json = #"""
    {"type":"folders","folders":[{"id":5,"title":"Work","emoji":"💼","origin":"auto","position":0,"chatIds":[1,2]}],
     "suggestions":[{"id":9,"kind":"add","folderId":5,"chatIds":[3],"chatTitles":["Golvik"],"text":"Add 1 to \"💼 Work\""},
                    {"id":10,"kind":"merge","fromId":5,"intoId":6,"chatIds":[],"chatTitles":[],"text":"Merge"},
                    {"id":11,"kind":"create","title":"Travel","emoji":"✈️","description":"Trips","chatIds":[3],"chatTitles":["Golvik"],"text":"New"}],
     "builtAt":1,"building":false}
    """#
    guard case .folders(let v) = LiveEvent.decode(Data(json.utf8)) else { Issue.record("not folders"); return }
    #expect(v.folders.map(\.title) == ["Work"] && v.folders[0].chatIds == [1, 2])
    #expect(v.suggestions.map(\.kind) == [.add, .merge, .create])
    #expect(v.suggestions[0].folderIds == [5] && v.suggestions[1].folderIds == [5, 6] && v.suggestions[2].title == "Travel")
    #expect(v.suggestions[0].why == "", "an older server gives no reason")
    // The reason under a row: the server's one line, whatever the kind.
    let why = #"{"type":"folders","folders":[],"suggestions":[{"id":1,"kind":"add","folderId":5,"chatIds":[3],"why":" Trip costs, like your Work chats "},{"id":2,"kind":"create","title":"T","why":"x","chatIds":[4]}]}"#
    guard case .folders(let w) = LiveEvent.decode(Data(why.utf8)) else { Issue.record("not folders"); return }
    #expect(w.suggestions[0].why == "Trip costs, like your Work chats")
    #expect(SuggestionItem(suggestion: w.suggestions[0], chatId: 3, chatTitle: "").reason == "Trip costs, like your Work chats")
    #expect(SuggestionItem(suggestion: w.suggestions[1], chatId: 4, chatTitle: "").reason == "x", "every kind shows its reason")
    // An older server's event without suggestions still carries the folders.
    guard case .folders(let old) = LiveEvent.decode(Data(#"{"type":"folders","folders":[{"id":1,"title":"A"}]}"#.utf8)) else { return }
    #expect(old.folders.count == 1 && old.suggestions.isEmpty)
  }

  @Test func createsAFolderAtTheEndWithItsChats() async {
    let s = store()
    await s.refresh()
    let f = await s.createFolder(title: "  Trips ", emoji: "✈️", chatIds: [102])
    #expect(f?.id ?? 0 > 0 && f?.title == "Trips")
    #expect(s.folders.last?.title == "Trips" && s.folders.last?.chatIds == [102] && s.folders.allSatisfy { $0.id > 0 })
    #expect(s.chats(inFolder: f?.id).map(\.id) == [102])
    #expect(await s.createFolder(title: "   ", emoji: "") == nil)
  }

  @Test func renamesAndChangesTheEmoji() async {
    let s = store()
    await s.refresh()
    await s.updateFolder(3, title: "Inbox")
    await s.updateFolder(3, emoji: "📬")
    #expect(s.folders.first { $0.id == 3 }.map { "\($0.emoji) \($0.title)" } == "📬 Inbox")
  }

  @Test func deletingAFolderKeepsItsChats() async {
    let s = store()
    await s.refresh()
    let chats = s.chats.count
    await s.deleteFolder(3)
    #expect(!ids(s).contains(3) && s.chats.count == chats)
    // The merge suggestion about it goes with it.
    #expect(!s.suggestions.contains { $0.folderIds.contains(3) })
  }

  @Test func draggingFoldersReordersThem() async {
    let s = store()
    await s.refresh()
    #expect(ids(s) == [1, 2, 3, 4])
    await s.moveFolders(from: IndexSet(integer: 3), to: 0)   // Personal to the top
    #expect(ids(s) == [4, 1, 2, 3])
    await s.moveFolders(from: IndexSet(integer: 0), to: 4)   // and to the bottom again
    #expect(ids(s) == [1, 2, 3, 4])
    await s.refresh()                                         // the server kept the order
    #expect(ids(s) == [1, 2, 3, 4])
    await s.moveFolders(from: IndexSet([0, 1]), to: 3)
    await s.refresh()
    #expect(ids(s) == [3, 1, 2, 4])
  }

  @Test func droppingChatsAddsThemOnceAndTheMenuToggles() async {
    let s = store()
    await s.refresh()
    await s.add([102, 103, 102], to: 4)
    #expect(s.folders.first { $0.id == 4 }?.chatIds == [105, 102, 103])
    await s.add([102], to: 4)
    #expect(s.folders.first { $0.id == 4 }?.chatIds == [105, 102, 103])
    #expect(s.folders(containing: 102).map(\.id) == [4])
    await s.toggle(102, in: 4)
    await s.toggle(102, in: 1)
    #expect(s.folders(containing: 102).map(\.id) == [1])
    await s.remove(101, from: 2)
    await s.refresh()
    #expect(s.folders(containing: 101).map(\.id) == [1] && s.folders(containing: 102).map(\.id) == [1])
  }

  @Test func acceptingAndDismissingSuggestions() async {
    let s = store(DemoBackend(wordDelay: 0, tidy: true))
    await s.refresh()
    #expect(s.suggestions.map(\.kind) == [.create, .add, .merge, .add, .add])
    #expect(s.suggestions(about: 5).map(\.id) == [2])
    #expect(s.suggestions[0].text == #"New folder "🤝 Suppliers" with 2 chats"# && s.suggestions[0].chatTitles == ["Chat B", "Supplier shortlist"])
    await s.decide(s.suggestions[1], accept: true)          // the Golvik trip into Trips
    #expect(s.folders.first { $0.id == 5 }?.chatIds.contains(102) == true)
    await s.decide(s.suggestions[0], accept: true)          // a Suppliers folder with its two chats
    #expect(s.folders.last.map { "\($0.emoji) \($0.title) \($0.chatIds)" } == "🤝 Suppliers [104, 109]")
    await s.decide(s.suggestions[0], accept: false)         // not the merge
    #expect(s.suggestions.map(\.id) == [4, 5] && ids(s).contains(1))
    await s.decide(s.suggestions[0], accept: false)
    await s.decide(s.suggestions[0], accept: false)
    await s.refresh()
    #expect(s.suggestions.isEmpty)
  }

  @Test func acceptingAMergeMovesTheChats() async {
    let s = store()
    await s.refresh()
    await s.decide(s.suggestions.first { $0.kind == .merge }!, accept: true)
    #expect(!ids(s).contains(1) && s.folders.first { $0.id == 2 }?.chatIds == [104, 101])
  }

  @Test func aRefusedChangeGoesBackToTheServersFolders() async {
    let backend = RefusingFolders()
    let s = store(backend)
    await s.refresh()
    let before = s.folders, sugg = s.suggestions
    await s.add([102], to: 4)
    await s.deleteFolder(1)
    await s.moveFolders(from: IndexSet(integer: 3), to: 0)
    await s.updateFolder(2, title: "Money")
    await s.decide(sugg[0], accept: false)
    #expect(await s.createFolder(title: "X", emoji: "") == nil)
    #expect(s.folders == before && s.suggestions == sugg)
    let refused = await backend.refused
    #expect(s.folderError == "No" && refused == 6)
  }
}

@MainActor @Suite struct ReadWhenSeenTests {
  /// Until every event of the reply has been handled (its "typing" off is the demo's last): on GitHub's slower Macs,
  /// with the whole suite on the main actor, they came seconds after the reply itself was in the list, and the unread
  /// count was looked at in between.
  func reply(in s: Store, chat: Int64) async {
    s.send(chatId: chat, text: "ping")
    func done() -> Bool {
      guard let last = s.chat(chat)?.lastMessage else { return false }
      return last.fromBot && last.text.contains("ping") && !last.streaming && !s.typing.contains(chat)
    }
    await until("the reply and its last event") { done() }
  }

  @Test func aReplyInTheChatOnScreenIsReadAlsoOnTheServer() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    s.start()
    await s.refresh(); await s.open(102)
    s.appActive = true
    await reply(in: s, chat: 102)
    #expect(s.chat(102)?.unreadCount == 0)
    // The server agrees (the menu bar count does not come back) once its "read" has reached it.
    await until("the server's count read") {
      await s.refresh()
      return s.chat(102)?.unreadCount == 0
    }
    #expect(s.chat(102)?.unreadCount == 0)
    s.stop()
  }

  @Test func aReplyWhileTheAppIsInTheBackgroundIsUnread() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    s.start()
    await s.refresh(); await s.open(102)
    s.appActive = false
    await reply(in: s, chat: 102)
    #expect(s.chat(102)?.unreadCount == 1)
    await never("the reply marked read", within: .milliseconds(100)) { s.chat(102)?.unreadCount != 1 }
    s.stop()
  }
}

/// A reply a catch-up fetched already finished (its live event held back while the catch-up ran, as on a reconnect or
/// on GitHub's slower Macs at start) is still read when he sees the chat and unread when he does not, once.
@MainActor @Suite struct CaughtUpReplyTests {
  func caughtUp(active: Bool) async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh(); await s.open(102)
    s.appActive = active
    let held = s.messages[102] ?? []
    let reply = Message(id: (held.map(\.id).max() ?? 0) + 1, chatId: 102, role: "assistant", text: "pong", date: Date().timeIntervalSince1970)
    // The catch-up's page: the reply, finished.
    s.noteFinished([reply], held: held)
    s.messages[102] = Merge.apply([reply], to: held)
    // Then its event.
    s.apply(.message(reply))
    s.apply(.message(reply))  // (an edit later, or the event twice: not news again)
    return s
  }

  @Test func onScreenItIsRead() async { #expect(await caughtUp(active: true).chat(102)?.unreadCount == 0) }
  @Test func inTheBackgroundItIsUnreadOnce() async { #expect(await caughtUp(active: false).chat(102)?.unreadCount == 1) }
}

@MainActor @Suite struct PreviewKeepsUnreadTests {
  @Test func aChatPreviewedBesideASuggestionStaysUnread() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh()
    guard let unread = s.chats.first(where: { $0.unreadCount > 0 }) else { Issue.record("the demo has an unread chat"); return }
    await s.open(unread.id, markRead: false)
    #expect(s.chat(unread.id)?.unreadCount == unread.unreadCount)
    #expect(s.visibleChatId != unread.id)
    await s.open(unread.id)
    #expect(s.chat(unread.id)?.unreadCount == 0)
  }
}
