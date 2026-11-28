import Foundation
import Testing
@testable import SuslikKit

/// Tidy up (feature: chats.folders.tidy, chats.tidy.hint): the server's view as the apps read it, where its row shows,
/// what a combine sends, and the demo's round trip (combine, confirm, undo, Not these, offline, the continue hint).
@Suite struct TidyDecodingTests {
  /// GET /api/v1/tidy as src/tidy.js writes it (groupJson, combineJson, viewWith), with a key this app does not know.
  static let view = #"""
  {"groups":[{"id":7,"folderIds":[3],"chatIds":[11,12,13],"headline":"These 3 chats are all about the Golvik trip",
    "about":"the Golvik trip","title":"Golvik trip","reason":"All plan the same 3–6 March trip","score":0.86,"future":1,
    "chats":[{"id":11,"title":"Flights","updatedAt":1790000000,"when":"2 days ago","state":"ok","note":"","confirm":[],"checked":true},
             {"id":12,"title":"Hotel","updatedAt":1790000100,"when":"2 days ago","state":"ask","note":"Pinned: it will be unpinned and archived","confirm":["pinned:12"],"checked":true},
             {"id":13,"title":"Dinner","updatedAt":1790000200,"when":"3 days ago","state":"blocked","note":"A background task is running here","confirm":[],"checked":false}]}],
   "recent":[{"id":4,"chatId":40,"title":"Car insurance","sourceIds":[41,42],"text":"Combined 2 chats into “Car insurance”",
     "undo":{"question":"Undo combining?","text":"The 2 chats come back from the archive. What about the new chat?","removeLabel":"Remove the new chat","keepLabel":"Keep it too"},
     "createdAt":1790000300}],
   "computedAt":1790000400,"computing":false}
  """#

  @Test func decodesTheServersView() throws {
    let v = try #require(TidyView.decode(Data(Self.view.utf8)))
    #expect(v.groups.count == 1 && v.recent.count == 1 && v.computedAt == 1_790_000_400 && !v.computing)
    let g = v.groups[0]
    #expect(g.id == 7 && g.folderIds == [3] && g.chatIds == [11, 12, 13] && g.title == "Golvik trip" && g.score == 0.86)
    #expect(g.headline == "These 3 chats are all about the Golvik trip" && g.reason == "All plan the same 3–6 March trip")
    #expect(g.chats.map(\.state) == [.ok, .ask, .blocked])
    #expect(g.chats[1].confirm == ["pinned:12"] && g.chats[1].note == "Pinned: it will be unpinned and archived" && g.chats[1].when == "2 days ago")
    #expect(g.chats[2].selectable == false && g.initiallyChecked == [11, 12], "a held-back chat is never ticked")
    let c = v.recent[0]
    #expect(c.chatId == 40 && c.sourceIds == [41, 42] && c.undo.removeLabel == "Remove the new chat" && c.undo.keepLabel == "Keep it too")
  }

  @Test func readsTheLiveEventAndOddValues() throws {
    let event = #"{"type":"tidy","groups":[{"id":1,"folderIds":[2],"chats":[{"id":5,"state":"later","checked":false},{"id":6}]}],"recent":[],"computedAt":5,"computing":true}"#
    guard case .tidy(let v)? = LiveEvent.decode(Data(event.utf8)) else { Issue.record("not a tidy event"); return }
    #expect(v.computing && v.groups[0].chatIds == [5, 6], "chatIds missing: the chats' own")
    #expect(v.groups[0].chats[0].state == .blocked, "a state this app does not know, unticked: held back")
    #expect(v.groups[0].chats[1].state == .ok && v.groups[0].chats[1].checked)
    // Nothing usable: no view, never a crash.
    #expect(TidyView.decode(Data("[1]".utf8)) == nil)
  }

  @Test func aChatCarriesItsContinueHint() throws {
    let json = #"{"id":9,"title":"Check-in","continueHint":{"chatId":3,"title":"Golvik hotel","text":"This looks like “Golvik hotel” from 2 days ago. Continue there?","continueLabel":"Continue there","dismissLabel":"Not now"}}"#
    let c = try JSONDecoder().decode(Chat.self, from: Data(json.utf8))
    #expect(c.continueHint == ContinueHint(chatId: 3, title: "Golvik hotel", text: "This looks like “Golvik hotel” from 2 days ago. Continue there?",
                                           continueLabel: "Continue there", dismissLabel: "Not now"))
    #expect(try JSONDecoder().decode(Chat.self, from: Data(#"{"id":9,"continueHint":null}"#.utf8)).continueHint == nil)
  }

  /// The row shows in a folder only when one of the view's groups names that folder in `folderIds`.
  @Test func groupsShowOnlyInTheFoldersTheyName() throws {
    let a = TidyGroup(id: 1, folderIds: [3, 4], headline: "A", title: "A", reason: "", chats: [])
    let b = TidyGroup(id: 2, folderIds: [4], headline: "B", title: "B", reason: "", chats: [])
    let v = TidyView(groups: [a, b])
    #expect(v.groups(in: 3).map(\.id) == [1])
    #expect(v.groups(in: 4).map(\.id) == [1, 2])
    #expect(v.groups(in: 5).isEmpty, "a folder no group names")
    #expect(v.groups(in: nil).isEmpty, "All Chats and the Archive have no Tidy up")
    #expect(TidyView().groups(in: 3).isEmpty)
  }

  @Test func theRequestSendsTheTickedChatsAndWhatWasConfirmed() throws {
    let g = try #require(TidyView.decode(Data(Self.view.utf8))).groups[0]
    // Ticked: all three (the held-back one cannot go), the pinned one's token agreed, and one the chat does not have.
    let r = TidyCombineRequest.make(g, checked: [13, 12, 11], folderId: 3, confirmed: ["pinned:12", "pinned:99"], clientKey: "k-1")
    #expect(r.chatIds == [11, 12], "the group's order, never a held-back chat")
    #expect(r.confirm == ["pinned:12"], "only ticked chats' tokens")
    #expect(r.path == "api/v1/tidy/groups/7/combine")
    let body = r.json
    #expect(body["chatIds"] as? [Int64] == [11, 12] && body["folderId"] as? Int64 == 3 && body["confirm"] as? [String] == ["pinned:12"])
    #expect(body["lang"] == nil && body["clientKey"] as? String == "k-1")
    #expect(body["background"] as? Bool == true, "the server answers at once with the job")
    // Unticking the pinned chat leaves its token out; outside a folder there is no folderId.
    let plain = TidyCombineRequest.make(g, checked: [11], folderId: nil, confirmed: ["pinned:12"], clientKey: "k-2")
    #expect(plain.chatIds == [11] && plain.confirm.isEmpty && plain.json["folderId"] == nil)
    #expect(TidyCombineRequest.make(g, checked: [11], folderId: nil, confirmed: []).clientKey != TidyCombineRequest.make(g, checked: [11], folderId: nil, confirmed: []).clientKey,
            "a key made per tap")
  }

  @Test func theGatewaySendsItWithItsIdempotencyKey() throws {
    let r = TidyCombineRequest(groupId: 7, chatIds: [11, 12], folderId: 3, confirm: ["pinned:12"], clientKey: "tap-1")
    let req = try GatewayClient(server: "https://gw.example.test", token: "t").combineRequest(r)
    #expect(req.httpMethod == "POST" && req.url?.path == "/api/v1/tidy/groups/7/combine")
    #expect(req.value(forHTTPHeaderField: "Idempotency-Key") == "tap-1" && req.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    let body = try #require(try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
    #expect(body["chatIds"] as? [Int] == [11, 12] && body["folderId"] as? Int == 3 && body["clientKey"] as? String == "tap-1")
  }

  @Test func readsWhyACombineWasRefused() throws {
    let confirm = GatewayError(status: 409, message: "Confirm first",
                               body: Data(#"{"error":"Confirm first","confirm":[{"token":"pinned:12","chatId":12,"text":"Hotel: Pinned: it will be unpinned and archived"}]}"#.utf8))
    #expect(TidyRefusal(confirm) == .confirm([TidyConfirm(token: "pinned:12", chatId: 12, text: "Hotel: Pinned: it will be unpinned and archived")], text: ""))
    let blocked = GatewayError(status: 409, message: "“Dinner” can’t be combined now", body: Data(#"{"error":"x","blocked":[{"chatId":13,"note":"A background task is running here"}]}"#.utf8))
    #expect(TidyRefusal(blocked) == .blocked([TidyBlocked(chatId: 13, note: "A background task is running here")]))
    #expect(TidyRefusal(GatewayError(status: 409, message: "These chats were already combined", body: Data(#"{"error":"x"}"#.utf8))) == nil)
    #expect(TidyRefusal(GatewayError(status: 503, message: "x", body: confirm.body)) == nil)
  }

  @Test func offlineSaysSoAndTheServersWordsStayItsOwn() {
    #expect(TidyOffline.combine.words(GatewayError(status: 0, message: "The Internet connection appears to be offline.")) == TidyOffline.combine.message)
    #expect(TidyOffline.combine.words(GatewayError.timedOut(after: 30)) == TidyOffline.combine.message)
    #expect(TidyOffline.undo.words(GatewayError(status: 503, message: "The bot is not reachable right now.")) == "The bot is not reachable right now.")
    #expect(TidyOffline.combine.message.contains("offline") && TidyOffline.dismiss.message.contains("server"))
  }
}

/// The demo server's Tidy up through the Store, as both apps drive it.
@MainActor @Suite struct TidyStoreTests {
  func store() async -> (Store, DemoBackend) {
    let backend = DemoBackend(wordDelay: 0, tidy: true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    return (s, backend)
  }

  /// The same with the live stream on (the jobs' progress comes by its events).
  func live() async -> (Store, DemoBackend) {
    let backend = DemoBackend(wordDelay: 0, tidy: true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.start()
    await s.refresh()
    await until { s.live }
    return (s, backend)
  }

  @Test func theDemosFoldersHaveTheirGroups() async {
    let (s, _) = await store()
    #expect(s.tidyGroups(in: DemoTidy.tripsFolder).map(\.title) == ["Golvik trip", "Cabin weekend", "Passport renewal"])
    #expect(s.tidyGroups(in: DemoTidy.workFolder).map(\.title) == ["Acme invoice"])
    #expect(s.tidyGroups(in: 1).isEmpty && s.tidyGroups(in: nil).isEmpty)
    #expect(s.tidy.recent.map(\.chatId) == [126])
    // The demo without Tidy up is the one the other tests count on.
    let plain = Store(session: s.session, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await plain.refresh()
    #expect(plain.tidy == TidyView() && plain.chats.count == 10 && plain.folders.count == 4)
  }

  @Test func combineAsksFirstThenCombinesAndUndoBringsThemBack() async throws {
    let (s, _) = await live()
    defer { s.stop() }
    let g = try #require(s.tidyGroups(in: DemoTidy.tripsFolder).first)
    // The pinned hotel chat is ticked: the server wants it confirmed.
    guard case .confirm(let ask) = await s.combine(g, checked: g.initiallyChecked, folderId: DemoTidy.tripsFolder, confirmed: []) else {
      Issue.record("combined without asking"); return
    }
    #expect(ask.tokens == ["pinned:121"] && ask.lines == ["Golvik hotel: Pinned: it will be unpinned and archived"])
    #expect(s.tidyGroups(in: DemoTidy.tripsFolder).first?.job == nil, "nothing changed")
    #expect(await s.combine(g, checked: g.initiallyChecked, folderId: DemoTidy.tripsFolder, confirmed: ask.tokens) == .started)
    try await untilOrStop("the combine done") { s.tidyGroups(in: DemoTidy.tripsFolder).first?.job?.state == .done }
    let job = try #require(s.tidyGroups(in: DemoTidy.tripsFolder).first?.job)
    let c = try #require(job.combine)
    // (Its events may wait behind the start's catch-up for a moment.)
    try await untilOrStop("the new chat listed, the originals archived") {
      s.folders.first { $0.id == DemoTidy.tripsFolder }?.chatIds.contains(job.chatId) == true && s.chat(123)?.archived == true
    }
    let chat = try #require(s.chat(job.chatId))
    #expect(chat.title == "Golvik trip" && c.chatId == chat.id && Set(c.sourceIds) == [120, 121, 123] && job.text == "Combined into “Golvik trip”")
    #expect(s.folders.first { $0.id == DemoTidy.tripsFolder }?.chatIds.contains(chat.id) == true)
    #expect(Set(s.archived.map(\.id)).isSuperset(of: [120, 121, 123]) && s.chat(122)?.archived == false, "the held-back chat stays")
    #expect(!s.tidy.recent.contains { $0.id == c.id }, "shown in its group's place, not in Recent")
    #expect(s.tidyJustCombined == nil, "nothing opens by itself")
    // Undo, removing the new chat: the chats are back (the hotel pinned again), the group offered again.
    #expect(await s.undoTidy(c, keepNew: false) == nil)
    #expect(s.chat(chat.id) == nil && s.chat(121)?.archived == false)
    await s.refresh()
    #expect(s.chat(121)?.pinned == true && s.chat(chat.id) == nil)
    #expect(s.tidyGroups(in: DemoTidy.tripsFolder).first.map { $0.id == g.id && $0.job == nil } == true && !s.tidy.recent.contains { $0.id == c.id })
  }

  @Test func undoCanKeepTheNewChat() async throws {
    let (s, _) = await live()
    defer { s.stop() }
    let g = try #require(s.tidyGroups(in: DemoTidy.workFolder).first)
    #expect(await s.combine(g, checked: g.initiallyChecked, folderId: DemoTidy.workFolder, confirmed: []) == .started)
    try await untilOrStop("the combine done") { s.tidyGroups(in: DemoTidy.workFolder).first?.job?.combine != nil }
    let job = try #require(s.tidyGroups(in: DemoTidy.workFolder).first?.job)
    try await untilOrStop("the new chat listed") { s.chat(job.chatId) != nil && s.chat(125)?.archived == true }
    #expect(await s.undoTidy(try #require(job.combine), keepNew: true) == nil)
    #expect(s.chat(job.chatId) != nil && s.chat(124)?.archived == false && s.chat(125)?.archived == false)
  }

  @Test func notTheseGoesAtOnceAndOfflineSaysSo() async throws {
    let (s, backend) = await store()
    let g = try #require(s.tidyGroups(in: DemoTidy.workFolder).first)
    await backend.setUnreachable(true)
    #expect(await s.combine(g, checked: g.initiallyChecked, folderId: DemoTidy.workFolder, confirmed: []) == .failed(TidyOffline.combine.message))
    #expect(s.tidyStarting.isEmpty && s.tidyGroups(in: DemoTidy.workFolder).first?.job == nil, "the row is as it was")
    #expect(await s.dismissTidy(g) == TidyOffline.dismiss.message)
    #expect(s.tidyGroups(in: DemoTidy.workFolder).map(\.id) == [g.id], "back once the server could not be told")
    await backend.setUnreachable(false)
    #expect(await s.dismissTidy(g) == nil)
    #expect(s.tidyGroups(in: DemoTidy.workFolder).isEmpty)
    await s.refresh()
    #expect(s.tidyGroups(in: DemoTidy.workFolder).isEmpty, "remembered")
  }

  @Test func aHeldBackChatIsRefusedWithTheServersWords() async throws {
    let (s, _) = await store()
    var g = try #require(s.tidyGroups(in: DemoTidy.tripsFolder).first)
    // As an app that thought the chat free: the server still says no, in its words.
    g.chats = g.chats.map { var c = $0; c.state = .ok; c.confirm = []; return c }
    guard case .failed(let words) = await s.combine(g, checked: [120, 122], folderId: DemoTidy.tripsFolder, confirmed: []) else {
      Issue.record("combined a held-back chat"); return
    }
    #expect(words.contains("Dinner in Golvik") && words.contains("background task"))
  }

  @Test func theContinueHintOpensTheEarlierChat() async throws {
    let (s, _) = await store()
    #expect(s.chat(DemoTidy.hintChat)?.continueHint?.chatId == DemoTidy.hotelChat)
    guard case .success(let target) = await s.continueHint(chatId: DemoTidy.hintChat) else { Issue.record("no chat to open"); return }
    #expect(target.id == DemoTidy.hotelChat && target.lastMessage?.text.contains("check in") == true)
    #expect(s.chat(DemoTidy.hintChat)?.continueHint == nil && s.chat(DemoTidy.hintChat)?.archived == true)
  }

  @Test func notNowTakesTheHintAway() async throws {
    let (s, backend) = await store()
    await backend.setUnreachable(true)
    #expect(await s.dismissHint(chatId: DemoTidy.hintChat) == TidyOffline.hint.message)
    #expect(s.chat(DemoTidy.hintChat)?.continueHint != nil, "back: the server was not told")
    await backend.setUnreachable(false)
    #expect(await s.dismissHint(chatId: DemoTidy.hintChat) == nil)
    await s.refresh()
    #expect(s.chat(DemoTidy.hintChat)?.continueHint == nil)
  }

  @Test func aNewChatInAFolderGoesThere() async throws {
    let (s, _) = await store()
    let c = try #require(await s.newChat(folderId: DemoTidy.tripsFolder))
    #expect(s.folders.first { $0.id == DemoTidy.tripsFolder }?.chatIds.contains(c.id) == true)
    // The untouched new chat is reused in its folder, not in another.
    #expect(await s.newChat(folderId: DemoTidy.tripsFolder)?.id == c.id)
    #expect(await s.newChat(folderId: DemoTidy.workFolder)?.id != c.id)
    await s.refresh()
    #expect(s.folders.first { $0.id == DemoTidy.tripsFolder }?.chatIds.contains(c.id) == true, "the server put it there")
  }

  @Test func theViewIsKeptOnDiskAndShownOffline() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("tidy-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("tidy.json")
    let (s, _) = await store()
    s.useTidyCache(url: url)
    await s.loadTidy()
    #expect(FileManager.default.fileExists(atPath: url.path))
    // A later launch with no server: the folder's row from what was kept.
    let offline = DemoBackend(wordDelay: 0)
    await offline.setUnreachable(true)
    let later = Store(session: s.session, backend: offline, outbox: Outbox(url: nil))
    later.useTidyCache(url: url)
    #expect(later.tidyGroups(in: DemoTidy.tripsFolder).map(\.title) == ["Golvik trip", "Cabin weekend", "Passport renewal"])
    await later.loadTidy()
    #expect(later.tidyGroups(in: DemoTidy.tripsFolder).count == 3, "unreachable: what is kept stays")
  }
}
