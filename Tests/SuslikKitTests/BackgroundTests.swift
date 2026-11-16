import Foundation
import Testing
@testable import SuslikKit

/// Background work (feature: chat.background_work): the gateway's snapshots → the chat's tasks, their lines and the
/// list's and window's words.
@Suite struct BackgroundTests {
  /// A snapshot in the shape the gateway sends (invented values) (docs/API.md "Background work").
  static let running = ##"""
  {"id":"bg_0123456789abcdef","chatId":111,"parentId":null,"runId":"r1","title":"Vexley meeting notes","model":"claude-fable-5-2",
   "modelLabel":"Fable 5.2","thinking":"high","status":"running","startedAt":1000000,"endedAt":null,"elapsedMs":372000,
   "step":{"kind":"note","label":"Reading “2026-04-09 Vexley”","helper":"Read April meetings"},"stepCount":14,
   "steps":[{"id":"s1","kind":"thinking","label":"Thinking","summary":"You want quotes","startedAt":1000100,"endedAt":1000200,"status":"done"},
            {"id":"s2","kind":"note","label":"Reading “2026-04-09 Vexley”","helper":"Read April meetings","startedAt":1000300,"endedAt":null,"status":"running"}],
   "helpers":[{"id":"bg_1","title":"Read April meetings","status":"running"}],"tokens":{"total":120000,"output":30000},
   "result":null,"error":null,"canCancel":true}
  """##

  static func event(_ json: String) -> LiveEvent? { LiveEvent.decode(Data(##"{"type":"background","background":"##.utf8) + Data(json.utf8) + Data("}".utf8)) }

  @Test func decodesTheGatewaysSnapshot() throws {
    let w = try JSONDecoder().decode(BackgroundWork.self, from: Data(BackgroundTests.running.utf8))
    #expect(w.isRunning && w.isTask && w.canCancel)
    #expect(w.title == "Vexley meeting notes" && w.modelLine == "Fable 5.2 · high")
    #expect(w.currentStep == "Reading “2026-04-09 Vexley”")
    #expect(w.steps.count == 2 && w.stepCount == 14)
    #expect(w.activitySteps.map(\.summary) == ["You want quotes", "Helper: Read April meetings"])
    guard case .background(let e)? = BackgroundTests.event(BackgroundTests.running) else { Issue.record("not a background event"); return }
    #expect(e == w)
    // A chat says how many tasks run for it.
    let chat = try JSONDecoder().decode(Chat.self, from: Data(##"{"id":111,"title":"t","backgroundRunning":2}"##.utf8))
    #expect(chat.backgroundRunning == 2)
    #expect(try JSONDecoder().decode(Chat.self, from: Data(##"{"id":1}"##.utf8)).backgroundRunning == 0)
  }

  @Test func finishedLinesAndClocks() {
    var w = BackgroundWork(id: "a", chatId: 1, title: "T", status: "done", startedAt: 0, endedAt: 18 * 60_000 + 20_000)
    #expect(w.finishedLine == "Done · 18 min")
    w.status = "failed"; w.error = "LLM request rejected"
    #expect(w.finishedLine == "Failed: LLM request rejected")
    w.error = nil
    #expect(w.finishedLine == "Failed: it stopped with an error")
    w.status = "cancelled"; w.endedAt = 42_000
    #expect(w.finishedLine == "Stopped · 42 s")
    #expect(BackgroundWork.duration(seconds: 3_900) == "1 h 5 min")
    #expect(BackgroundWork.duration(seconds: 7_200) == "2 h")
    #expect(BackgroundWork.clock(seconds: 372) == "6:12")
    #expect(BackgroundWork.clock(seconds: 3_725) == "1:02:05")
    let r = BackgroundWork(id: "b", chatId: 1, title: "T", startedAt: 1_000)
    #expect(r.elapsed(now: 373_000) == 372)
    #expect(r.currentStep == "Starting…")
  }

  @Test func finishedTasksGoWhereTheyFinished() {
    let msgs = [Message(id: 1, chatId: 1, role: "user", text: "go", date: 100), Message(id: 2, chatId: 1, role: "assistant", text: "started", date: 200),
                Message(id: 3, chatId: 1, role: "assistant", text: "here is the file", date: 900)]
    let entries = Timeline.entries(msgs, firstUnread: nil)
    let failed = BackgroundWork(id: "f", chatId: 1, title: "F", status: "failed", startedAt: 110_000, endedAt: 150_000)
    let done = BackgroundWork(id: "d", chatId: 1, title: "D", status: "done", startedAt: 210_000, endedAt: 800_000)
    let running = BackgroundWork(id: "r", chatId: 1, title: "R", startedAt: 850_000)
    var helper = BackgroundWork(id: "h", chatId: 1, title: "H", status: "done", startedAt: 210_000, endedAt: 700_000)
    helper.parentId = "d"
    let early = BackgroundWork(id: "e", chatId: 1, title: "E", status: "done", startedAt: 0, endedAt: 50_000)
    let out = Timeline.attach([done, running, failed, helper, early], to: entries)
    #expect(out.map { $0.background.map(\.id) } == [["f"], ["d"], []], "under the message before they ended; helpers and running ones not")
    #expect(out.map(\.id) == [1, 2, 3])
  }

  @MainActor @Test func storeFollowsEventsAndSnapshots() async throws {
    let backend = DemoBackend(wordDelay: 0)
    let store = Store(session: Session(server: "demo", token: "t", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    await store.refresh()
    // The demo chat says it works in the background before this Mac has seen its tasks.
    #expect(store.isWorkingInBackground(111))
    #expect(store.backgroundSubtitle(111) == nil)
    await store.loadBackground()
    #expect(store.backgroundTasks(111).map(\.id) == ["bg_demo_first", "bg_demo_october", "bg_demo_deck"], "oldest first")
    #expect(store.runningBackground(111).map(\.id) == ["bg_demo_deck"])
    let started = store.runningBackground(111)[0].startedAt
    #expect(store.backgroundSubtitle(111, now: started + 6 * 60_000 + 30_000) == "working · 6 min")
    #expect(!store.isWorkingInBackground(101))
    // Live: a step, then done.
    var w = store.runningBackground(111)[0]
    w.step = BackgroundStep(id: "s15", kind: "note", label: "Writing “Vexley material”")
    store.apply(.background(w))
    #expect(store.runningBackground(111)[0].currentStep == "Writing “Vexley material”")
    w.status = "done"; w.endedAt = started + 18 * 60_000; w.canCancel = false
    w.result = BackgroundResult(summary: "Collected 14 quotes", files: [BackgroundFile(name: "Vexley material.md")])
    store.apply(.background(w))
    #expect(store.runningBackground(111).isEmpty)
    #expect(!store.isWorkingInBackground(111))
    #expect(store.backgroundSubtitle(111) == nil)
    #expect(store.backgroundTasks(111).first { $0.id == w.id }?.finishedLine == "Done · 18 min")
    // Another device stopped the other one: a stale running snapshot from a reconnect is replaced by the newer state.
    var other = BackgroundWork(id: "bg_x", chatId: 111, title: "X", startedAt: started)
    store.apply(.background(other))
    #expect(store.isWorkingInBackground(111))
    other.status = "cancelled"; other.endedAt = started + 1_000
    store.apply(.background(other))
    #expect(!store.isWorkingInBackground(111))
    // Stop through the gateway.
    let fresh = Store(session: Session(server: "demo", token: "t", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await fresh.loadBackground(chatId: 111)
    #expect(await fresh.cancelBackground("bg_demo_deck") == nil)
    #expect(fresh.backgroundTasks(111).first { $0.id == "bg_demo_deck" }?.status == "cancelled")
    #expect(await fresh.cancelBackground("nope") != nil)
    // A deleted chat takes its tasks with it.
    fresh.apply(.chatDeleted(111))
    #expect(fresh.backgroundTasks(111).isEmpty)
  }
}
