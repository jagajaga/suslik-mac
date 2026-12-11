import Foundation
import Testing
@testable import SuslikKit

/// The organiser's archiving shown at once (ArchiveHold.swift; owner: "If I tidy or archive chats, I should see that
/// immediately, even if on the server it's working async"), on the demo server: the chats leave the list before the
/// server answers, a list from before the job got to them does not bring them back, a job that stops on a failure puts
/// back exactly the chats it did not archive and says why, and Undo brings them back at once.
/// Demo preview: 102 Trip to Golvik, 105 Week plan, 110 Sample budget. feature: chats.folders.suggestions
@MainActor @Suite struct ArchiveHoldTests {
  let ids: [Int64] = [102, 105, 110]

  func store() async -> (Store, DemoBackend) {
    let b = DemoBackend(wordDelay: 0, organiser: true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, outbox: Outbox(url: nil))
    await s.refresh()
    return (s, b)
  }

  func until(_ what: String, _ ok: () async -> Bool) async {
    for _ in 0..<500 { if await ok() { return }; try? await Task.sleep(for: .milliseconds(10)) }
    Issue.record("never: \(what)")
  }

  func inList(_ s: Store, _ id: Int64) -> Bool { s.chats.contains { $0.id == id } }
  func inArchive(_ s: Store, _ id: Int64) -> Bool { s.archived.contains { $0.id == id } }

  @Test func theChatsLeaveTheListBeforeTheServerAnswers() async throws {
    let (s, b) = await store()
    #expect(ids.allSatisfy { inList(s, $0) })
    await b.holdOrganiserAnswer(true)
    let task = try #require(s.approveOrganiser(exclude: []))
    for id in ids { #expect(!inList(s, id) && inArchive(s, id), "\(id) moved at once") }
    await b.holdOrganiserAnswer(false)
    await task.value
    #expect(s.lastError == nil)
  }

  @Test func aStaleListDoesNotBringThemBack() async throws {
    let (s, b) = await store()
    await b.holdOrganiser(true) // the job waits before its first chat: the server still lists all three
    await s.approveOrganiser(exclude: [])?.value
    #expect(await b.chatList.filter { ids.contains($0.id) }.allSatisfy { !$0.archived }, "the server has not got to them")
    await s.refresh()
    for id in ids { #expect(!inList(s, id) && inArchive(s, id), "a list from before the job got to \(id) does not bring it back") }
    // A chat event from before the job got to it: neither.
    var stale = try #require(await b.chatList.first { $0.id == 110 })
    stale.archived = false
    s.apply(.chat(stale))
    #expect(!inList(s, 110))
    await b.holdOrganiser(false)
    await until("done") { await s.refresh(); return s.organiser.archiving == nil }
    for id in ids { #expect(inArchive(s, id)) }
    #expect(s.lastError == nil)
  }

  @Test func aFailurePutsBackOnlyTheChatsTheServerDidNotArchiveAndSaysWhy() async throws {
    let (s, b) = await store()
    await b.failOrganiser(true) // the job stops after its first chat
    await s.approveOrganiser(exclude: [])?.value
    await until("the job stopped") { await s.refresh(); return s.organiser.archiving?.failed == true }
    await until("the two come back") { inList(s, 105) && inList(s, 110) }
    #expect(!inList(s, 102) && inArchive(s, 102), "the chat the server archived stays archived")
    #expect(!inArchive(s, 105) && !inArchive(s, 110))
    await until("he is told why") { s.lastError != nil }
    #expect(s.lastError == "2 chats couldn't be archived and are back in your list: the server is busy right now")
    await s.refresh()
    #expect(s.lastError != nil, "a list that loads does not take the message away")
    // Try again: the same two leave at once, and this time the job finishes.
    await b.holdOrganiserAnswer(true)
    let task = try #require(s.approveOrganiser(exclude: []))
    #expect(!inList(s, 105) && !inList(s, 110), "Try again moves them at once")
    await b.holdOrganiserAnswer(false)
    await task.value
    await until("all archived") { await s.refresh(); return s.organiser.archiving == nil }
    for id in ids { #expect(inArchive(s, id)) }
  }

  @Test func undoBringsTheChatsBackAtOnce() async throws {
    let (s, b) = await store()
    await s.tidyChatsNow()?.value
    let tidy = try #require(s.organiser.preview?.items.map(\.chatId))
    await b.holdOrganiser(true)
    await s.approveOrganiser(exclude: [])?.value
    for id in tidy { #expect(!inList(s, id)) }
    let undo = Task { await s.undoTidyNow() }
    await Task.yield()
    for id in tidy { #expect(inList(s, id), "\(id) back before the server answers") }
    await b.holdOrganiser(false)
    await undo.value
    await s.refresh()
    for id in tidy { #expect(inList(s, id) && !inArchive(s, id), "\(id) stays back") }
  }

  @Test func theHoldItself() {
    var h = ArchiveHold()
    h.archive([1, 2, 3])
    var view = OrganiserView()
    var ended = h.onView(view)
    #expect(!ended, "a view from before the server took it does not end it")
    view.archiving = OrganiserArchiving(count: 3, failed: true, reason: "old", text: "")
    ended = h.onView(view)
    #expect(!ended, "nor an earlier failure (Try again)")
    view.archiving = .running(3)
    ended = h.onView(view)
    #expect(!ended)
    h.seen(2, archived: false)
    #expect(h.over(2) == true, "the hold wins over the server's stale word")
    view.archiving = OrganiserArchiving(count: 3, archived: 1, failed: true, reason: "busy", text: "")
    ended = h.onView(view)
    #expect(ended && h.isSettling && h.over(3) == true, "held until a fresh list")
    h.seen(1, archived: true); h.seen(2, archived: false) // the fresh list
    let r = h.settled()
    #expect(r?.back == [2, 3] && r?.archived == [1: true, 2: false] && !h.active)
    #expect(ArchiveHold.backText(r) == "2 chats couldn't be archived and are back in your list: busy")
    let again = h.archive([], carryOn: true)
    #expect(again == [2, 3], "Try again takes those two")
    h.seen(2, archived: true); h.seen(3, archived: true)
    let done = h.onConfirmed()
    #expect(done?.back == [] && ArchiveHold.backText(done) == nil)
    h.undo()
    #expect(h.over(1) == false && h.over(3) == false, "Undo puts back the whole approval")
    let undone = h.cancel()
    #expect(undone?.back == [], "nothing to say after Undo")
    h.archive([7])
    let failed = h.cancel()
    #expect(failed?.back == [7] && ArchiveHold.backText(ArchiveHold.Release(archived: [:], back: [7], reason: nil)) == nil,
            "a failed request puts it back; its own error says why")
  }
}
