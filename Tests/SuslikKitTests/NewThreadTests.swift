import Foundation
import Testing
@testable import SuslikKit

/// Continue in New Chat (feature: chats.new_thread): the server's answers as the apps read them, what a continue sends,
/// which automations are asked about and which only mentioned, the offline refusal, and the demo's round trip.
@Suite struct NewThreadDecodingTests {
  /// POST /api/v1/chats/:id/continue as src/new-thread.js answers (result(): chatView, sourceChatId, continueId,
  /// automations), with a key this app does not know.
  static let answer = #"""
  {"chat":{"id":41,"title":"Harbour Lofts booking","sourceChatIds":[7],"updatedAt":1790000000,"lastReadId":1,
    "lastMessage":{"id":1,"chatId":41,"role":"assistant","text":"Continued from **[Trip](suslik://chat/7)**","date":1790000000}},
   "sourceChatId":7,"continueId":3,"future":true,
   "automations":[{"id":"job-1","name":"Price check","movable":true},{"id":"job-2","name":"Forecast at 7:00","movable":false}]}
  """#

  @Test func decodesTheServersAnswer() throws {
    let r = try ContinueResult.decode(Data(Self.answer.utf8))
    #expect(r.chat.id == 41 && r.chat.title == "Harbour Lofts booking" && r.chat.sourceChatIds == [7])
    #expect(r.sourceChatId == 7 && r.continueId == 3 && !r.reused)
    #expect(r.automations == [ThreadAutomation(id: "job-1", name: "Price check", movable: true),
                              ThreadAutomation(id: "job-2", name: "Forecast at 7:00", movable: false)])
    // The same key again: the same chat, `reused`; no automations listed, a number for an id, no sourceChatId.
    let again = try ContinueResult.decode(Data(#"{"chat":{"id":41,"sourceChatIds":[7]},"continueId":3,"reused":true,"automations":[{"id":12,"name":"x"}]}"#.utf8))
    #expect(again.reused && again.sourceChatId == 7 && again.automations == [ThreadAutomation(id: "12", name: "x", movable: false)],
            "movable only when the server says so")
    #expect(throws: (any Error).self) { try ContinueResult.decode(Data(#"{"sourceChatId":7}"#.utf8)) }
  }

  @Test func decodesWhatMoved() throws {
    let json = #"{"moved":[{"id":"job-1","name":"Price check"}],"chat":{"id":41,"title":"Harbour Lofts booking"},"automations":[{"id":"job-2","name":"Forecast","movable":false}]}"#
    let m = try MovedAutomations.decode(Data(json.utf8))
    #expect(m.moved.map(\.id) == ["job-1"] && m.chat?.id == 41 && m.automations.map(\.id) == ["job-2"])
    #expect(try MovedAutomations.decode(Data("{}".utf8)) == MovedAutomations(moved: [], chat: nil, automations: []))
  }

  @Test func theRequestCarriesTheMessageAndTheKey() throws {
    let r = ContinueRequest(chatId: 7, fromMessageId: 12, clientKey: "click-1")
    let req = try GatewayClient(server: "https://gw.example.test", token: "t").continueRequest(r)
    #expect(req.httpMethod == "POST" && req.url?.path == "/api/v1/chats/7/continue")
    #expect(req.value(forHTTPHeaderField: "Idempotency-Key") == "click-1" && req.value(forHTTPHeaderField: "Authorization") == "Bearer t")
    let body = try #require(try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: Any])
    #expect(body["fromMessageId"] as? Int == 12 && body["lang"] == nil && body["clientKey"] as? String == "click-1")
    #expect(ContinueRequest(chatId: 7, fromMessageId: 12).clientKey != ContinueRequest(chatId: 7, fromMessageId: 12).clientKey, "a key per click")
  }
}

extension StubbedNetworkTests {
  /// The gateway client against the contract's shapes, the network stubbed.
  @Suite struct NewThreadGatewayTests {
    func client() -> GatewayClient {
      StubURLProtocol.reset()
      return GatewayClient(server: "https://gw.example.test", token: "t", protocols: [StubURLProtocol.self])
    }

    @Test func continuesAndMovesAsTheContractSays() async throws {
      let c = client()
      StubURLProtocol.reply { r in
        r.url?.path.hasSuffix("/automations") == true
          ? (200, Data(#"{"moved":[{"id":"job-1","name":"Price check"}],"chat":{"id":41},"automations":[]}"#.utf8))
          : (200, Data(NewThreadDecodingTests.answer.utf8))
      }
      let r = try await c.continueChat(ContinueRequest(chatId: 7, fromMessageId: 12, clientKey: "k"))
      #expect(r.chat.id == 41 && r.automations.count == 2)
      let sent = try #require(StubURLProtocol.requests.last)
      #expect(sent.url?.path == "/api/v1/chats/7/continue" && sent.value(forHTTPHeaderField: "Idempotency-Key") == "k")
      let moved = try await c.moveThreadAutomations(sourceChatId: 7, chatId: 41, jobIds: ["job-1"])
      #expect(moved.moved.map(\.name) == ["Price check"])
      let move = try #require(StubURLProtocol.requests.last)
      #expect(move.httpMethod == "POST" && move.url?.path == "/api/v1/chats/7/continue/automations")
      let body = try #require(try JSONSerialization.jsonObject(with: move.httpBody ?? Data()) as? [String: Any])
      #expect(body["chatId"] as? Int == 41 && body["jobIds"] as? [String] == ["job-1"])
    }

    @Test func refusalsComeInTheServersWordsAndNoAnswerAsOffline() async throws {
      let c = client()
      StubURLProtocol.reply { _ in (409, Data(#"{"error":"There is nothing in this chat to continue yet."}"#.utf8)) }
      do { _ = try await c.continueChat(ContinueRequest(chatId: 7, fromMessageId: 12)); Issue.record("no refusal") }
      catch { #expect(NewThreadOffline.words(error) == "There is nothing in this chat to continue yet.") }
      StubURLProtocol.reply { _ in (503, Data(#"{"error":"The bot is not reachable right now, so its automations cannot be moved. Try again in a minute."}"#.utf8)) }
      do { _ = try await c.moveThreadAutomations(sourceChatId: 7, chatId: 41, jobIds: ["job-1"]); Issue.record("no refusal") }
      catch { #expect(NewThreadOffline.words(error).hasPrefix("The bot is not reachable right now")) }
      StubURLProtocol.fail(.notConnectedToInternet)
      do { _ = try await c.continueChat(ContinueRequest(chatId: 7, fromMessageId: 12)); Issue.record("an answer offline") }
      catch { #expect(NewThreadOffline.words(error) == NewThreadOffline.message) }
    }
  }
}

/// Which automations are asked about (movable), which only mentioned (the others), and when it is refused offline.
@Suite struct NewThreadPlanTests {
  func result(_ automations: [ThreadAutomation]) -> ContinueResult {
    var chat = Chat(id: 41, title: "New")
    chat.sourceChatIds = [7]
    return ContinueResult(chat: chat, sourceChatId: 7, continueId: 1, automations: automations)
  }

  @Test func movableOnesAreAskedTheOthersOnlyMentioned() {
    let price = ThreadAutomation(id: "a", name: "Price check", movable: true)
    let report = ThreadAutomation(id: "b", name: "Weekly report", movable: true)
    let forecast = ThreadAutomation(id: "c", name: "Forecast", movable: false)
    var plan = NewThreadPlan(result([price, forecast, report]))
    #expect(plan.chatId == 41 && plan.sourceChatId == 7)
    #expect(plan.asks == [price, report] && plan.staying == [forecast])
    #expect(plan.question == price, "one question at a time, in the server's order")
    #expect(NewThreadPlan.question(price) == "Automation “Price check” reports to the old chat. Move it to the new chat?")
    #expect(plan.stayNote == "Automation “Forecast” stays with the old chat.")
    plan.answered("a")
    #expect(plan.question == report)
    plan.answered("b")
    #expect(plan.question == nil && !plan.isEmpty, "the note stays until closed")
  }

  @Test func nothingToSettleWithoutAutomations() {
    let plan = NewThreadPlan(result([]))
    #expect(plan.isEmpty && plan.question == nil && plan.stayNote == nil)
    let onlyStaying = NewThreadPlan(result([ThreadAutomation(id: "c", name: "Forecast", movable: false), ThreadAutomation(id: "d", name: "Digest", movable: false)]))
    #expect(onlyStaying.question == nil, "nothing that can't move is ever asked about")
    #expect(onlyStaying.stayNote?.contains("“Forecast”") == true && onlyStaying.stayNote?.contains("“Digest”") == true)
  }

  @Test func offlineIsRefusedInTheAppsWords() {
    #expect(NewThreadOffline.refusal(live: false) == NewThreadOffline.message)
    #expect(NewThreadOffline.refusal(live: true) == nil)
    #expect(NewThreadOffline.message == "Needs a connection to the server")
    #expect(NewThreadOffline.words(GatewayError(status: 0, message: "The Internet connection appears to be offline.")) == NewThreadOffline.message)
    #expect(NewThreadOffline.words(GatewayError.timedOut(after: 120)) == NewThreadOffline.message)
    #expect(NewThreadOffline.words(URLError(.notConnectedToInternet)) == NewThreadOffline.message)
    #expect(NewThreadOffline.words(GatewayError(status: 404, message: "Message not found")) == "Message not found")
  }
}

/// The demo server's Continue in New Chat through the Store, as both apps drive it.
@MainActor @Suite struct NewThreadStoreTests {
  let trip = Message(id: DemoNewThread.tripMessage, chatId: DemoNewThread.tripChat, role: "user", text: "Find me a hotel in Golvik", date: 0)

  func until(_ ok: @MainActor () -> Bool) async {
    // Up to the tests' wait (Eventually.swift), not 2 s: it returns the moment `ok` holds.
    let end = ContinuousClock.now.advanced(by: waitLimit)
    while !ok(), ContinuousClock.now < end { try? await Task.sleep(nanoseconds: 10_000_000) }
  }

  /// A store with its live connection open (as the apps are when online).
  func live(tidy: Bool = false) async -> (Store, DemoBackend) {
    let backend = DemoBackend(wordDelay: 0, tidy: tidy)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.start()
    await s.refresh()
    await until { s.live }
    return (s, backend)
  }

  @Test func continuesInANewChatLinkedBothWays() async throws {
    let (s, backend) = await live()
    defer { s.stop() }
    let id = try #require(await s.startNewThread(from: trip))
    let chat = try #require(s.chat(id))
    #expect(chat.title == "Harbour Lofts booking" && chat.sourceChatIds == [DemoNewThread.tripChat])
    #expect(s.newThreadStarting.isEmpty && s.newThreadProblem == nil)
    await s.open(id)
    let digest = try #require(s.messages[id]?.first)
    #expect(digest.fromBot && digest.text.hasPrefix("Continued from **[Trip to Golvik](suslik://chat/102)**"))
    #expect(digest.text.contains("Files: itinerary.md, harbour-lofts.png, golvik-plan.png"))
    // The source chat's line arrives as a normal message.
    await until { s.chat(DemoNewThread.tripChat)?.lastMessage?.text.hasPrefix("→ Continued in") == true }
    #expect(s.chat(DemoNewThread.tripChat)?.lastMessage?.text == "→ Continued in [Harbour Lofts booking](suslik://chat/\(id))")
    // The server's list says the same, and no other chat changed.
    await s.refresh()
    #expect(s.chat(DemoNewThread.tripChat)?.lastMessage?.text.hasPrefix("→ Continued in") == true)
    #expect((s.chats + s.archived).filter { $0.lastMessage?.text.hasPrefix("→") == true }.map(\.id) == [DemoNewThread.tripChat])
    // Its automations: the price check asked about, the forecast mentioned; nothing moved yet.
    let plan = try #require(s.newThreadPlans[id])
    #expect(plan.asks.map(\.id) == ["job-price"] && plan.staying.map(\.id) == ["job-weather"])
    #expect(await backend.threadDemo.automations[DemoNewThread.tripChat]?.map(\.id) == ["job-price", "job-weather"], "never moved without the click")
  }

  @Test func moveMovesOnlyWhatWasClickedAndKeepSendsNothing() async throws {
    let (s, backend) = await live()
    defer { s.stop() }
    let id = try #require(await s.startNewThread(from: trip))
    let price = try #require(s.newThreadPlans[id]?.question)
    #expect(await s.moveThreadAutomation(price, chatId: id) == nil)
    #expect(await backend.threadDemo.automations[DemoNewThread.tripChat]?.map(\.id) == ["job-weather"])
    #expect(await backend.threadDemo.automations[id]?.map(\.id) == ["job-price"])
    #expect(s.newThreadPlans[id]?.question == nil && s.newThreadPlans[id]?.stayNote?.contains("Golvik forecast at 7:00") == true)
    s.forgetNewThreadNote(chatId: id)
    #expect(s.newThreadPlans[id] == nil)

    // Another continue, answered Keep Here: the server is not asked, the automation stays with the trip chat.
    let (k, keepBackend) = await live()
    defer { k.stop() }
    let other = try #require(await k.startNewThread(from: trip))
    k.keepThreadAutomation(try #require(k.newThreadPlans[other]?.question), chatId: other)
    #expect(k.newThreadPlans[other]?.question == nil)
    #expect(await keepBackend.threadDemo.automations[DemoNewThread.tripChat]?.map(\.id) == ["job-price", "job-weather"])
  }

  @Test func aRefusedMoveShowsTheServersWords() async throws {
    let (s, _) = await live()
    defer { s.stop() }
    let id = try #require(await s.startNewThread(from: trip))
    // As an app that thought the forecast movable: the server says no, in its words; the question is answered.
    let forecast = ThreadAutomation(id: "job-weather", name: "Golvik forecast at 7:00", movable: true)
    let words = try #require(await s.moveThreadAutomation(forecast, chatId: id))
    #expect(words == "Automation “Golvik forecast at 7:00” reports to this chat in a way that can’t be moved.")
  }

  @Test func offlineItSaysSoAndSendsNothing() async throws {
    // No live connection: refused before anything is sent.
    let backend = DemoBackend(wordDelay: 0)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    let before = s.chats.count
    #expect(!s.live)
    #expect(await s.startNewThread(from: trip) == nil)
    #expect(s.newThreadProblem == NewThreadProblem(chatId: DemoNewThread.tripChat, text: NewThreadOffline.message))
    #expect(await backend.threadDemo.nextId == 1 && s.chats.count == before, "nothing sent, nothing made, nothing queued")
    s.clearNewThreadProblem()
    #expect(s.newThreadProblem == nil)

    // Live, but the request gets no answer: the same sentence.
    let (l, lb) = await live()
    defer { l.stop() }
    await lb.setUnreachable(true)
    #expect(await l.startNewThread(from: trip) == nil)
    #expect(l.newThreadProblem?.text == NewThreadOffline.message && l.newThreadStarting.isEmpty)
    // The connection gone: the app's own state says offline, and so does the action.
    await lb.setOffline(true)
    await until { !l.live }
    #expect(!l.live)
    l.clearNewThreadProblem()
    #expect(await l.startNewThread(from: trip) == nil && l.newThreadProblem?.text == NewThreadOffline.message)
    await lb.setOffline(false)
  }

  @Test func theSameClickTwiceIsOneChatAndTheFoldersFollow() async throws {
    let (s, _) = await live(tidy: true)
    defer { s.stop() }
    let once = try #require(await s.startNewThread(from: trip, clientKey: "click-1"))
    let twice = try #require(await s.startNewThread(from: trip, clientKey: "click-1"))
    #expect(once == twice)
    // A chat in a folder continues in that folder.
    let hotel = Message(id: 1, chatId: DemoTidy.hotelChat, role: "user", text: "", date: 0)
    let id = try #require(await s.startNewThread(from: hotel))
    #expect(s.folders.first { $0.id == DemoTidy.tripsFolder }?.chatIds.contains(id) == true)
    #expect(s.newThreadPlans[id] == nil, "no automations, nothing to settle")
    // An unknown message: the server's words.
    #expect(await s.startNewThread(from: Message(id: 999, chatId: DemoTidy.hotelChat, role: "user", text: "", date: 0)) == nil)
    #expect(s.newThreadProblem?.text == "Message not found")
  }
}
