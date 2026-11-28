import Foundation
import Testing
@testable import SuslikKit

/// Tidy up's background combines and Combine all (feature: chats.folders.tidy.background, chats.folders.tidy.combine_all):
/// the jobs, the indicator and Chat.combining as the apps read them, what Combine all sends and asks, an older server's
/// answers, when the app asks again, and the demo's jobs through the Store.
@Suite struct TidyJobDecodingTests {
  /// GET /api/v1/tidy as src/tidy.js viewWith writes it while a combine runs and after one failed.
  static let view = #"""
  {"groups":[
     {"id":7,"folderIds":[3],"chatIds":[11,12],"headline":"These 2 chats are all about the cabin weekend","title":"Cabin weekend","reason":"r",
      "chats":[{"id":11,"title":"Cabin booking","state":"ok","checked":true},{"id":12,"title":"Packing","state":"ok","checked":true}],
      "job":{"id":40,"groupId":7,"state":"running","step":"summarising","text":"Summarising 2 chats…","chatId":90,"title":"Cabin weekend",
             "chatIds":[11,12],"combineId":0,"combine":null,"error":"","retryLabel":"","createdAt":1790000000,"updatedAt":1790000005}},
     {"id":8,"folderIds":[3],"chatIds":[13,14],"headline":"These 2 chats are all about the passport","title":"Passport","reason":"r",
      "chats":[{"id":13,"title":"Photos"},{"id":14,"title":"Appointment"}],
      "job":{"id":41,"groupId":8,"state":"failed","step":"summarising","text":"Couldn’t combine: The summary took too long. Nothing was lost: the chats are as they were.",
             "chatId":0,"chatIds":[13,14],"error":"The summary took too long","retryLabel":"Retry"}},
     {"id":9,"folderIds":[3],"chats":[{"id":15},{"id":16}],"job":null}],
   "recent":[],"jobs":[{"id":40,"groupId":7,"state":"running"},{"id":41,"groupId":8,"state":"failed"},{"id":42,"groupId":1,"state":"paused"}],
   "activity":{"active":1,"failed":1,"done":0,"text":"Combining 1 group… · 1 group couldn’t be combined"},"computedAt":5,"computing":false}
  """#

  @Test func readsTheJobsTheIndicatorAndTheChatBeingMade() throws {
    let v = try #require(TidyView.decode(Data(Self.view.utf8)))
    let running = try #require(v.groups[0].job)
    #expect(running.id == 40 && running.state == .running && running.isActive && running.text == "Summarising 2 chats…" && running.chatId == 90)
    #expect(!v.groups[0].waiting, "a group being combined does not wait for him")
    let failed = try #require(v.groups[1].job)
    #expect(failed.state == .failed && !failed.isActive && failed.retryLabel == "Retry" && failed.error == "The summary took too long")
    #expect(v.groups[1].waiting, "a failed one can be combined again")
    #expect(v.groups[2].job == nil && v.groups[2].waiting)
    #expect(v.jobs.map(\.state) == [.running, .failed, .running], "a state this app does not know: still under way")
    #expect(v.activity == TidyActivity(active: 1, failed: 1, done: 0, text: "Combining 1 group… · 1 group couldn’t be combined"))
    #expect(v.hasActiveJob && v.activity?.doneOnly == false)
    #expect(TidyActivity(active: 0, failed: 0, done: 2, text: "Combined 2 groups").doneOnly)
    // An older server's view: no jobs, no indicator.
    let old = try #require(TidyView.decode(Data(#"{"groups":[],"recent":[],"activity":null}"#.utf8)))
    #expect(old.jobs.isEmpty && old.activity == nil && !old.hasActiveJob)
    // The live event carries the same.
    let event = #"{"type":"tidy","groups":[],"recent":[],"jobs":[{"id":1,"groupId":2,"state":"queued"}],"activity":{"active":1,"text":"Combining 1 group…"}}"#
    guard case .tidy(let e)? = LiveEvent.decode(Data(event.utf8)) else { Issue.record("not a tidy event"); return }
    #expect(e.jobs.first?.state == .queued && e.activity?.text == "Combining 1 group…")
  }

  @Test func aChatBeingMadeSaysSo() throws {
    let json = #"{"id":90,"title":"Cabin weekend","combining":{"jobId":40,"state":"summarising","text":"summarising…"}}"#
    let c = try JSONDecoder().decode(Chat.self, from: Data(json.utf8))
    #expect(c.combining == ChatCombining(jobId: 40, state: "summarising", text: "summarising…"))
    #expect(try JSONDecoder().decode(Chat.self, from: Data(#"{"id":90,"combining":null}"#.utf8)).combining == nil)
    // Kept on disk and read back the same.
    #expect(try JSONDecoder().decode(Chat.self, from: JSONEncoder().encode(c)).combining == c.combining)
  }

  @Test func readsABackgroundAnswerAndAnOlderServersOne() throws {
    let now = #"{"job":{"id":40,"groupId":7,"state":"queued","text":"Combining…","chatId":90},"view":{"groups":[],"recent":[],"jobs":[{"id":40,"groupId":7,"state":"queued"}]}}"#
    let a = try TidyStart.decode(Data(now.utf8))
    #expect(a.job?.id == 40 && a.job?.state == .queued && a.view?.jobs.count == 1 && a.done == nil)
    // A server from before: it ignored `background` and answered once done.
    let old = #"{"combine":{"id":4,"chatId":90,"title":"Cabin weekend","sourceIds":[11,12],"text":"Combined 2 chats into “Cabin weekend”"},"chat":{"id":90,"title":"Cabin weekend"}}"#
    let b = try TidyStart.decode(Data(old.utf8))
    #expect(b.job == nil && b.view == nil && b.done?.combine.id == 4 && b.done?.chat.id == 90)
    let job = TidyJob.done(try #require(b.done), group: TidyGroup(id: 7, folderIds: [3], headline: "h", title: "Cabin weekend", reason: "", chats: []))
    #expect(job.state == .done && job.groupId == 7 && job.chatId == 90 && job.combine?.id == 4 && job.id < 0 && job.text == "Combined into “Cabin weekend”")
    #expect(throws: GatewayError.self) { try TidyStart.decode(Data("{}".utf8)) }
    let all = try TidyAllStart.decode(Data(#"{"jobs":[{"id":1,"groupId":2,"state":"queued"}],"skipped":[{"groupId":3,"error":"This suggestion was turned down"}]}"#.utf8))
    #expect(all.jobs.map(\.id) == [1] && all.skipped == [.init(groupId: 3, error: "This suggestion was turned down")] && all.view == nil)
  }

  static func group(_ id: Int64, _ chats: [TidyChat], job: TidyJob? = nil) -> TidyGroup {
    TidyGroup(id: id, folderIds: [3], headline: "These \(chats.count) chats are all about \(id)", title: "T\(id)", reason: "", chats: chats, job: job)
  }

  @Test func combineAllSendsEveryWaitingGroupAsTicked() throws {
    let a = Self.group(1, [TidyChat(id: 11, title: "A"), TidyChat(id: 12, title: "B", state: .ask, note: "Pinned", confirm: ["pinned:12"]),
                           TidyChat(id: 13, title: "C", state: .blocked, checked: false)])
    let b = Self.group(2, [TidyChat(id: 21, title: "D"), TidyChat(id: 22, title: "E"), TidyChat(id: 23, title: "F")])
    let c = Self.group(3, [TidyChat(id: 31, title: "G"), TidyChat(id: 32, title: "H")])
    let busy = Self.group(4, [TidyChat(id: 41, title: "I"), TidyChat(id: 42, title: "J")], job: TidyJob(id: 9, groupId: 4, state: .running, text: "x"))
    let failed = Self.group(5, [TidyChat(id: 51, title: "K"), TidyChat(id: 52, title: "L")], job: TidyJob(id: 8, groupId: 5, state: .failed, text: "x"))
    // Group 3 unticked down to one: left out, not counted. The blocked chat never goes, ticked or not.
    let r = TidyCombineAllRequest.make([a, b, c, busy, failed], checked: [1: [11, 12, 13], 3: [31]], folderId: 3,
                                        confirmed: ["pinned:12", "pinned:99"], clientKey: "tap")
    #expect(r.groups == [.init(id: 1, chatIds: [11, 12]), .init(id: 2, chatIds: [21, 22, 23]), .init(id: 5, chatIds: [51, 52])])
    #expect(r.confirm == ["pinned:12"] && r.chatCount == 7 && r.path == "api/v1/tidy/combine-all")
    #expect(r.label == "Combine All · 3 groups, 7 chats")
    #expect(TidyCombineAllRequest.make([c], checked: [3: [31]], folderId: 3, confirmed: []).label == "Combine All")
    // (One group's "1 group" comes from the string catalog, which unit tests do not load: PluralGuardTests checks it.)
    #expect(TidyCombineAllRequest.make([c, busy], checked: [:], folderId: 3, confirmed: []).groups.map(\.id) == [3])
    let body = r.json
    let groups = try #require(body["groups"] as? [[String: Any]])
    #expect(groups.map { $0["id"] as? Int64 } == [1, 2, 5] && groups[0]["chatIds"] as? [Int64] == [11, 12])
    #expect(body["folderId"] as? Int64 == 3 && body["confirm"] as? [String] == ["pinned:12"] && body["clientKey"] as? String == "tap" && body["lang"] == nil)
    let req = try GatewayClient(server: "https://gw.example.test", token: "t").combineAllRequest(r)
    #expect(req.httpMethod == "POST" && req.url?.path == "/api/v1/tidy/combine-all" && req.value(forHTTPHeaderField: "Idempotency-Key") == "tap")
    // An older server: each group on its own, its key the tap's and its place.
    let one = r.single(r.groups[1], index: 1)
    #expect(one.groupId == 2 && one.chatIds == [21, 22, 23] && one.clientKey == "tap:1" && one.folderId == 3 && one.json["background"] as? Bool == true)
  }

  @Test func oneQuestionForEveryGroup() throws {
    let a = Self.group(1, [TidyChat(id: 11, title: "Flights"), TidyChat(id: 12, title: "Hotel", state: .ask, note: "Pinned: it will be unpinned and archived", confirm: ["pinned:12"])])
    let b = Self.group(2, [TidyChat(id: 21, title: "Cabin booking", state: .ask, note: "Automation “Deposit” will move to the new chat", confirm: ["automation:21"]),
                           TidyChat(id: 22, title: "Packing")])
    let c = Self.group(3, [TidyChat(id: 31, title: "G"), TidyChat(id: 32, title: "H")])
    let ask = try #require(TidyAsk.before([(a, a.initiallyChecked), (b, b.initiallyChecked), (c, c.initiallyChecked)]))
    #expect(ask.lines == ["These 2 chats are all about 1:\n• Hotel: Pinned: it will be unpinned and archived",
                          "These 2 chats are all about 2:\n• Cabin booking: Automation “Deposit” will move to the new chat"])
    #expect(ask.tokens == ["pinned:12", "automation:21"] && ask.intro.isEmpty)
    #expect(ask.message == ask.lines.joined(separator: "\n\n"))
    // One group: its chats, no headline. Unticked: nothing to ask.
    #expect(TidyAsk.before([(a, a.initiallyChecked)])?.lines == ["Hotel: Pinned: it will be unpinned and archived"])
    #expect(TidyAsk.before([(a, [11]), (c, c.initiallyChecked)]) == nil)
    // The server's 409 for Combine all: one list, by group, under its line.
    let list = [TidyConfirm(token: "pinned:12", chatId: 12, groupId: 1, text: "Hotel: Pinned"), TidyConfirm(token: "automation:21", chatId: 21, groupId: 2, text: "Cabin booking: Automation"),
                TidyConfirm(token: "automation:11", chatId: 11, groupId: 1, text: "Flights: Automation")]
    let server = TidyAsk.refused(list, intro: "3 chats need your OK before 3 groups are combined:", groups: [a, b, c], agreed: ["pinned:9"])
    #expect(server.lines == ["These 2 chats are all about 1:\n• Hotel: Pinned\n• Flights: Automation", "These 2 chats are all about 2:\n• Cabin booking: Automation"])
    #expect(server.tokens == ["pinned:9", "pinned:12", "automation:21", "automation:11"], "what he agreed to is kept")
    #expect(server.message.hasPrefix("3 chats need your OK before 3 groups are combined:\n\nThese 2 chats are all about 1:\n• Hotel"))
    // One group's 409 (or an older server's, without groupId): the lines alone.
    #expect(TidyAsk.refused([TidyConfirm(token: "t", chatId: 12, text: "Hotel: Pinned")], intro: "", groups: [a], agreed: []).lines == ["Hotel: Pinned"])
  }

  @Test func readsCombineAllsRefusal() throws {
    let body = #"{"error":"Confirm first","title":"Before combining","text":"2 chats need your OK before 3 groups are combined:","confirm":[{"token":"pinned:12","chatId":12,"groupId":1,"text":"Hotel: Pinned"},{"token":"automation:21","chatId":21,"groupId":2,"text":"Cabin: Automation"}]}"#
    guard case .confirm(let list, let text)? = TidyRefusal(GatewayError(status: 409, message: "Confirm first", body: Data(body.utf8))) else {
      Issue.record("not read"); return
    }
    #expect(text == "2 chats need your OK before 3 groups are combined:" && list.map(\.groupId) == [1, 2] && list[1].token == "automation:21")
    let blocked = #"{"error":"x","blocked":[{"chatId":13,"groupId":2,"note":"In a live call right now"}]}"#
    #expect(TidyRefusal(GatewayError(status: 409, message: "x", body: Data(blocked.utf8))) == .blocked([TidyBlocked(chatId: 13, note: "In a live call right now")]))
  }

  @Test func asksAgainOnlyWhileACombineRuns() {
    let running = TidyView(jobs: [TidyJob(id: 1, groupId: 2, state: .running, text: "")])
    let queuedOnGroup = TidyView(groups: [TidyJobDecodingTests.group(2, [], job: TidyJob(id: 1, groupId: 2, state: .queued, text: ""))])
    let settled = TidyView(jobs: [TidyJob(id: 1, groupId: 2, state: .done, text: ""), TidyJob(id: 2, groupId: 3, state: .failed, text: "")])
    #expect(TidyPoll.interval(running, live: false) == 3 && TidyPoll.interval(running, live: true) == 15)
    #expect(TidyPoll.interval(queuedOnGroup, live: false) == 3)
    #expect(TidyPoll.interval(settled, live: false) == nil && TidyPoll.interval(TidyView(), live: false) == nil)
    #expect(!TidyPoll.due(running, live: false, since: 2.9) && TidyPoll.due(running, live: false, since: 3))
    #expect(!TidyPoll.due(running, live: true, since: 14) && TidyPoll.due(running, live: true, since: 15))
    #expect(!TidyPoll.due(settled, live: false, since: 1000))
  }

  /// The Mac sheet's scrolling part never ends on Recent's header with nothing under it.
  @Test func theFoldNeverLeavesRecentsHeaderAlone() {
    // Fits: as tall as the content (at least the least).
    #expect(TidyFold.height(content: 300, limit: 520, keep: 250...290) == 300)
    #expect(TidyFold.height(content: 60, limit: 520, keep: nil) == TidyFold.least)
    // Taller, the cut between the header (top 480) and the end of its first row (540): up to just above the header.
    #expect(TidyFold.height(content: 600, limit: 520, keep: 480...540) == 480)
    // Taller, the cut elsewhere: the limit.
    #expect(TidyFold.height(content: 900, limit: 520, keep: 700...760) == 520)
    #expect(TidyFold.height(content: 900, limit: 520, keep: 400...460) == 520)
    #expect(TidyFold.height(content: 900, limit: 520, keep: nil) == 520)
    // Never smaller than the least.
    #expect(TidyFold.height(content: 900, limit: 520, keep: 40...600) == TidyFold.least)
    // The limit keeps the sheet inside its window: a 640-point window gets a shorter scrolling part than a 900 one.
    #expect(TidyFold.limit(window: 640) == 400 && TidyFold.limit(window: 800) == 560 && TidyFold.limit(window: 1400) == 600)
    #expect(TidyFold.limit(window: 400) == 200 && TidyFold.limit(window: nil) == 520)
  }
}

/// The demo server's background combines through the Store, as both apps drive them.
@MainActor @Suite struct TidyJobStoreTests {
  func live() async -> (Store, DemoBackend) {
    let backend = DemoBackend(wordDelay: 0, tidy: true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.start()
    await s.refresh()
    await until { s.live }
    return (s, backend)
  }

  let trips = DemoTidy.tripsFolder, work = DemoTidy.workFolder

  @Test func combineAnswersAtOnceAndTheNewChatSaysSummarising() async throws {
    let (s, backend) = await live()
    defer { s.stop() }
    await backend.holdTidyJobs(true)
    let g = try #require(s.tidyGroups(in: work).first)
    #expect(await s.combine(g, checked: g.initiallyChecked, folderId: work, confirmed: []) == .started)
    // At once: the row says so, the new chat is listed "summarising…", nothing is archived yet.
    let job = try #require(s.tidyGroups(in: work).first?.job)
    #expect(job.state == .queued && job.text == "Combining…" && s.tidyStarting.isEmpty)
    // (Its events may wait behind the start's catch-up for a moment.)
    try await untilOrStop("the new chat listed in the folder") { s.chats(inFolder: work).contains { $0.id == job.chatId } }
    let chat = try #require(s.chat(job.chatId))
    #expect(s.combiningText(chat) == "summarising…")
    #expect(s.chat(124)?.archived == false && s.tidyWaiting(in: work).isEmpty)
    #expect(s.tidyActivity?.text == "Combining 1 group…")
    let entry = try #require(s.tidyEntry(in: nil), "All Chats shows the indicator")
    #expect(entry.folderId == work && entry.waiting.isEmpty && entry.activity?.active == 1)
    await backend.holdTidyJobs(false)
    try await untilOrStop("the combine done") { s.tidyGroups(in: work).first?.job?.state == .done }
    try await untilOrStop("the chat's digest") { s.chat(job.chatId)?.combining == nil }
    #expect(s.combiningText(try #require(s.chat(job.chatId))) == nil && s.chat(124)?.archived == true && s.chat(125)?.archived == true)
    #expect(s.chat(job.chatId)?.lastMessage?.text.hasPrefix("I combined 2 chats into this one") == true)
    #expect(s.tidyActivity?.text == "Combined 1 group")
    // Open: the new chat shows its Undo bar.
    let done = try #require(s.tidyGroups(in: work).first?.job?.combine)
    s.showCombined(done)
    #expect(s.tidyJustCombined == done)
  }

  @Test func aStaleSummarisingGoesOnceTheJobIsDone() async throws {
    let (s, _) = await live()
    defer { s.stop() }
    let g = try #require(s.tidyGroups(in: work).first)
    _ = await s.combine(g, checked: g.initiallyChecked, folderId: work, confirmed: [])
    try await untilOrStop("the combine done") { s.tidyGroups(in: work).first?.job?.state == .done }
    let job = try #require(s.tidyGroups(in: work).first?.job)
    try await untilOrStop("its chat finished") { s.chat(job.chatId).map { $0.combining == nil } == true }
    // A chat event that missed the end still says "summarising…": the view knows better.
    var stale = try #require(s.chat(job.chatId))
    stale.combining = ChatCombining(jobId: job.id, state: "summarising", text: "summarising…")
    s.apply(.chat(stale))
    #expect(s.chat(job.chatId)?.combining != nil)
    await until("the view's word on the job wins") { s.chat(job.chatId).map { s.combiningText($0) == nil } == true }
  }

  @Test func combineAllAsksOnceThenEveryGroupRunsAndTheFailedOneRetries() async throws {
    let (s, backend) = await live()
    defer { s.stop() }
    s.tidyDoneAfter = 0.05
    let groups = s.tidyWaiting(in: trips)
    #expect(groups.map(\.id) == [1, 3, 4])
    // One question for the pinned hotel chat (group 1) and the cabin's automation (group 3).
    let local = try #require(TidyAsk.before(groups.map { ($0, $0.initiallyChecked) }))
    #expect(local.tokens == ["pinned:121", "automation:130"] && local.lines.count == 2)
    #expect(local.lines[0].hasPrefix("These 4 chats are all about the Golvik trip:\n• Golvik hotel: Pinned"))
    // Sent without them, the server asks the same, once, for all groups.
    guard case .confirm(let ask) = await s.combineAll(groups, checked: [:], folderId: trips, confirmed: []) else {
      Issue.record("combined without asking"); return
    }
    #expect(ask.intro == "2 chats need your OK before 3 groups are combined:" && ask.tokens == local.tokens && ask.lines == local.lines)
    #expect(s.tidy.jobs.isEmpty, "nothing started")
    await backend.holdTidyJobs(true)
    #expect(await s.combineAll(groups, checked: [:], folderId: trips, confirmed: ask.tokens) == .started)
    #expect(Set(s.tidy.jobs.map(\.groupId)) == [1, 3, 4] && s.tidyWaiting(in: trips).isEmpty)
    #expect(s.tidyEntry(in: trips)?.activity?.text == "Combining 3 groups…")
    await backend.holdTidyJobs(false)
    try await untilOrStop("all settled") { !s.tidy.hasActiveJob && s.tidy.jobs.count == 3 }
    let byGroup = Dictionary(uniqueKeysWithValues: s.tidyGroups(in: trips).compactMap { g in g.job.map { (g.id, $0) } })
    #expect(byGroup[1]?.state == .done && byGroup[3]?.state == .done && byGroup[4]?.state == .failed)
    #expect(byGroup[4]?.text == "Couldn’t combine: The summary took too long. Nothing was lost: the chats are as they were." && byGroup[4]?.chatId == 0)
    #expect(s.chat(132)?.archived == false && s.chat(133)?.archived == false, "nothing lost")
    #expect(s.tidyActivity?.text == "Combined 2 groups · 1 group couldn’t be combined")
    // The failed one waits for him again (with why): Combine All would offer it alone.
    #expect(s.tidyWaiting(in: trips).map(\.id) == [4])
    #expect(s.tidyRecent(in: trips).isEmpty, "done ones are in their places, not in Recent")
    #expect(await s.retryTidy(try #require(byGroup[4]), folderId: trips) == .started)
    try await untilOrStop("retried") { s.tidyGroups(in: trips).first { $0.id == 4 }?.job?.state == .done }
    try await untilOrStop("the done indicator goes after a moment") { s.tidyActivity == nil }
    #expect(s.tidyEntry(in: trips) == nil, "nothing left to say")
  }

  @Test func aFailedCombinesMessageCanBeClosed() async throws {
    let (s, backend) = await live()
    defer { s.stop() }
    let g = try #require(s.tidyGroups(in: trips).first { $0.id == 4 })
    _ = await s.combine(g, checked: g.initiallyChecked, folderId: trips, confirmed: [])
    try await untilOrStop("failed") { s.tidyGroups(in: trips).first { $0.id == 4 }?.job?.state == .failed }
    let job = try #require(s.tidyGroups(in: trips).first { $0.id == 4 }?.job)
    await backend.setUnreachable(true)
    #expect(await s.dismissTidyJob(job) == TidyOffline.hint.message)
    #expect(s.tidyGroups(in: trips).first { $0.id == 4 }?.job?.id == job.id, "back: the server was not told")
    #expect(await s.retryTidy(job, folderId: trips) == .failed(TidyOffline.retry.message))
    await backend.setUnreachable(false)
    #expect(await s.dismissTidyJob(job) == nil)
    #expect(s.tidyGroups(in: trips).first { $0.id == 4 }.map { $0.job == nil && $0.waiting } == true)
  }

  @Test func offlineCombineAllSaysSo() async throws {
    let (s, backend) = await live()
    defer { s.stop() }
    await backend.setUnreachable(true)
    let groups = s.tidyWaiting(in: trips)
    #expect(await s.combineAll(groups, checked: [:], folderId: trips, confirmed: ["pinned:121", "automation:130"]) == .failed(TidyOffline.combine.message))
    #expect(s.tidyStarting.isEmpty && s.tidy.jobs.isEmpty)
  }

  @Test func anOlderServerCombinesBeforeAnsweringAndHasNoCombineAll() async throws {
    // No live stream: what is on screen is what the answers say (the older server's events would follow).
    let backend = DemoBackend(wordDelay: 0, tidy: true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    await backend.setTidyLegacy(true)
    let g = try #require(s.tidyGroups(in: work).first)
    #expect(await s.combine(g, checked: g.initiallyChecked, folderId: work, confirmed: []) == .started)
    // Its answer meant done: the group in its place as "Combined into …", with Open and Undo; not in Recent meanwhile.
    let job = try #require(s.tidyGroups(in: work).first { $0.id == g.id }?.job)
    #expect(job.state == .done && job.text == "Combined into “Acme invoice”" && s.chat(job.chatId) != nil && s.chat(124)?.archived == true)
    #expect(!s.tidy.recent.contains { $0.id == job.combine?.id } && s.tidyWaiting(in: work).isEmpty)
    // Combine all: a 404, so one group after another; what they ask comes back as one question.
    guard case .confirm(let ask) = await s.combineAll(s.tidyWaiting(in: trips), checked: [:], folderId: trips, confirmed: []) else {
      Issue.record("no question"); return
    }
    #expect(ask.tokens == ["pinned:121", "automation:130"] && ask.lines.count == 2 && ask.lines[0].hasPrefix("These 4 chats are all about the Golvik trip:\n• "))
    // The passport group asked nothing and was tried: its first try fails in the demo, said without stopping the rest.
    #expect(s.tidyGroups(in: trips).first { $0.id == 4 }?.job == nil)
    #expect(await s.combineAll(s.tidyWaiting(in: trips), checked: [:], folderId: trips, confirmed: ask.tokens) == .started)
    #expect([1, 3, 4].allSatisfy { id in s.tidyGroups(in: trips).first { $0.id == id }?.job?.state == .done })
    #expect(s.tidyStarting.isEmpty)
  }

  @Test func theNewChatStaysReadWhenItsDigestsComeIn() async throws {
    let (s, _) = await live()
    defer { s.stop() }
    var replied: [Int64] = []
    s.onBotReply = { c, _, _ in replied.append(c.id) }
    let g = try #require(s.tidyGroups(in: work).first)
    #expect(await s.combine(g, checked: g.initiallyChecked, folderId: work, confirmed: []) == .started)
    try await untilOrStop("the combine done") { s.tidyGroups(in: work).first?.job?.state == .done }
    let job = try #require(s.tidyGroups(in: work).first?.job)
    // (Listed and finished: its events may wait behind the start's catch-up for a moment.)
    try await untilOrStop("the chat's digest") {
      s.chat(job.chatId).map { $0.combining == nil && $0.lastMessage?.text.hasPrefix("I combined 2 chats into this one") == true } == true
    }
    let chat = try #require(s.chat(job.chatId))
    #expect(chat.unreadCount == 0 && !replied.contains(job.chatId), "no unread badge, no notification for the digests")
  }

  @Test func recentIsPerFolder() async {
    let (s, _) = await live()
    defer { s.stop() }
    #expect(s.tidyRecent(in: trips).isEmpty, "no Recent header in Trips")
    #expect(s.tidyRecent(in: work).map(\.chatId) == [126])
    #expect(s.tidyEntry(in: trips)?.waiting.count == 3 && s.tidyEntry(in: trips)?.activity == nil)
    #expect(s.tidyEntry(in: nil) == nil, "All Chats: nothing running, no row")
  }
}

/// A combine's new chat comes from the gateway read up to its first message (lastReadId); the digests later change that
/// same message (a `message` event for its id). Whether or not the app loaded the chat's messages, that edit is not a
/// reply: no unread count, no notification. A reply after it still is.
@MainActor @Suite struct CombinedChatStaysReadTests {
  @Test func anEditOfAMessageAlreadyReadIsNotNews() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh()
    var replied: [Int64] = []
    s.onBotReply = { c, _, _ in replied.append(c.id) }
    let now = Date().timeIntervalSince1970
    let seed = Message(id: 9001, chatId: 900, role: "assistant", text: "Combining 2 chats into this one; a summary of each follows in a moment.", date: now)
    var made = Chat(id: 900, title: "Cabin weekend", updatedAt: now, lastMessage: seed)
    made.lastReadId = seed.id
    s.apply(.chat(made))
    #expect(s.chat(900)?.unreadCount == 0)
    var digest = seed
    digest.text = "I combined 2 chats into this one. The originals are archived and linked below."
    s.apply(.message(digest))
    #expect(s.chat(900)?.lastMessage?.text == digest.text)
    #expect(s.chat(900)?.unreadCount == 0 && replied.isEmpty)
    let reply = Message(id: 9002, chatId: 900, role: "assistant", text: "Shall I book the boat for Saturday?", date: now + 1)
    s.apply(.message(reply))
    #expect(s.chat(900)?.unreadCount == 1 && replied == [900])
  }
}
