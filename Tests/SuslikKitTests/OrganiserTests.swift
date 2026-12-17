import Foundation
import Testing
@testable import SuslikKit

/// The chat organiser (Organiser.swift): the view as the gateway sends it, and the demo's flow the apps show: the
/// preview's card, Archive N with some unticked (they become Keep visible), the note with Undo, the Archive's reasons.
/// Demo preview: 102 Trip to Golvik, 105 Week plan, 110 Sample budget; 106 Book club archived.
@MainActor @Suite struct OrganiserTests {
  func store(organiser: Bool = true) async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                  backend: DemoBackend(wordDelay: 0, organiser: organiser), outbox: Outbox(url: nil))
    await s.refresh()
    return s
  }

  /// Archive pressed and carried out: the request, then the demo server's archiving in the background until it is
  /// done (the app hears it from live events; here it asks again).
  func archive(_ s: Store, exclude: Set<Int64>) async {
    await s.approveOrganiser(exclude: exclude)?.value
    await until("the demo's archiving finished") {
      await s.refresh()
      return s.organiser.archiving == nil
    }
  }

  @Test func decodesTheGatewaysView() throws {
    let json = """
      {"enabled": true, "approved": false,
       "preview": {"count": 2, "text": "Suslik can archive 2 chats you haven't needed",
                   "items": [{"chatId": 7, "title": "Old trip", "reason": "Trip is over", "kind": "event", "lastOpened": 1762128000},
                             {"chatId": 9, "title": "Tax 2024", "reason": "Filed; nothing due"}]},
       "note": {"run": 41, "at": 1762200000, "count": 8, "text": "Archived Old trip, Tax 2024 + 6"},
       "today": {"archived": 8, "filed": 1, "suggests": 3},
       "reasons": {"7": "Trip is over", "x": "dropped"},
       "archiving": {"count": 12, "done": 3, "archived": 2, "failed": true, "reason": "OpenClaw did not answer",
                     "text": "Archived 2 of 12 chats: OpenClaw did not answer", "later": 1},
       "keepVisible": [12, 13]}
      """
    let v = try #require(OrganiserView.decode(Data(json.utf8)))
    #expect(v.enabled && !v.approved)
    #expect(v.preview?.count == 2 && v.preview?.items.map(\.chatId) == [7, 9])
    #expect(v.preview?.items[0].lastOpened == 1762128000 && v.preview?.items[1].lastOpened == 0 && v.preview?.items[1].kind == "")
    #expect(v.note == OrganiserNote(run: 41, at: 1762200000, count: 8, text: "Archived Old trip, Tax 2024 + 6"))
    #expect(v.today == OrganiserToday(archived: 8, filed: 1, suggests: 3))
    #expect(v.reasons == [7: "Trip is over"])
    #expect(v.keepVisible == [12, 13])
    #expect(v.archiving == OrganiserArchiving(count: 12, done: 3, archived: 2, failed: true, reason: "OpenClaw did not answer",
                                              text: "Archived 2 of 12 chats: OpenClaw did not answer"))
    #expect(OrganiserView.decode(Data(#"{"archiving": {"text": "Archiving 3 chats…"}}"#.utf8))?.archiving == OrganiserArchiving(count: 0, text: "Archiving 3 chats…"))
    // Kept and read back the same.
    #expect(OrganiserView.decode(try JSONEncoder().encode(v)) == v)
  }

  @Test func decodesTheFolderPart() throws {
    let json = """
      {"enabled": true, "preview": {"count": 0, "items": [], "title": "Tidy your folders?", "folders":
        {"before": 10, "after": 2, "text": "10 folders become 2", "detail": "Each chat goes in one folder.", "rows": [
          {"id": 4, "title": "Travel", "emoji": "🧳", "chats": 24, "yours": false, "was": "Trips", "from": [{"title": "Golvik", "emoji": ""}, {"title": "Hotels"}]},
          {"id": 5, "title": "Cabin", "chats": 1, "yours": true}]}},
       "note": {"run": 3, "count": 2, "text": "Filed A, B in Travel", "detail": "Undo takes them out again."}}
      """
    let v = try #require(OrganiserView.decode(Data(json.utf8)))
    let f = try #require(v.preview?.folders)
    #expect(v.preview?.isEmpty == false)
    #expect(f.line == "10 folders become 2" && f.before == 10 && f.after == 2)
    #expect(f.rows.map(\.name) == ["🧳 Travel", "Cabin"])
    #expect(f.rows.map(\.line) == ["24 chats · was Trips · with Golvik, Hotels", "1 chat · yours, stays as it is"])
    #expect(v.note?.detail == "Undo takes them out again.")
    #expect(OrganiserView.decode(try JSONEncoder().encode(v)) == v)
    let none = OrganiserView.decode(Data(#"{"enabled": true, "preview": {"items": [], "folders": null}}"#.utf8))
    #expect(none?.preview?.isEmpty == true)
  }

  /// Only folders to tidy: the card, then approved with them; nothing is archiving, and the note's Undo puts them back.
  @Test func onlyFolders() async throws {
    let s = await store()
    let b = try #require(s.backend as? DemoBackend)
    await b.offerFolders(only: true)
    await s.refresh()
    guard case .preview(let p)? = s.organiserCard else { Issue.record("no preview card"); return }
    #expect(p.items.isEmpty && p.text == "Suslik can tidy your folders: 10 folders become 4")
    let chats = s.chats.map(\.id)
    let task = try #require(s.approveOrganiser(exclude: [], folders: true))
    #expect(s.organiser.archiving == nil, "no \"Archiving 0 chats…\"")
    await task.value
    #expect(await b.organiserFolderSays == [true])
    #expect(s.chats.map(\.id) == chats)
    guard case .note(let n)? = s.organiserCard else { Issue.record("no note card"); return }
    #expect(n.text == "10 folders are now 4" && n.detail == "Each chat is in one folder now.")
    #expect(await s.undoOrganiser() == nil)
    #expect(s.organiser.note == nil)
  }

  /// What is sent about the folders: the switch when the preview showed them, nothing when it did not.
  @Test func foldersAreNamedOnlyWhenShown() async throws {
    let s = await store()
    let b = try #require(s.backend as? DemoBackend)
    await s.approveOrganiser(exclude: [], folders: true)?.value
    let t = await store()
    let c = try #require(t.backend as? DemoBackend)
    await c.offerFolders()
    await t.refresh()
    await t.approveOrganiser(exclude: [], folders: false)?.value
    #expect(await b.organiserFolderSays == [nil])
    #expect(await c.organiserFolderSays == [false])
  }

  @Test func aMissingOrNullPartIsEmpty() throws {
    let v = try #require(OrganiserView.decode(Data(#"{"preview": null, "note": null}"#.utf8)))
    #expect(v == OrganiserView())
  }

  @Test func theLiveEventCarriesTheWholeView() {
    let ev = LiveEvent.decode(Data(#"{"type": "organiser", "enabled": true, "approved": true, "note": {"run": 3, "count": 1, "text": "Archived Old trip"}, "keepVisible": [5]}"#.utf8))
    guard case .organiser(let v)? = ev else { Issue.record("not an organiser event: \(String(describing: ev))"); return }
    #expect(v.approved && v.note?.run == 3 && v.keepVisible == [5])
  }

  @Test func aSuggestionSaysWhenTheOrganiserWouldFileIt() throws {
    let s = try JSONDecoder().decode(FolderSuggestion.self, from: Data(#"{"id": 1, "kind": "add", "folderId": 2, "chatIds": [3], "wouldFile": true}"#.utf8))
    #expect(s.wouldFile)
    let plain = try JSONDecoder().decode(FolderSuggestion.self, from: Data(#"{"id": 1, "kind": "add"}"#.utf8))
    #expect(!plain.wouldFile)
  }

  @Test func previewApproveWithExcludeNoteAndUndo() async throws {
    let s = await store()
    guard case .preview(let p)? = s.organiserCard else { Issue.record("no preview card"); return }
    #expect(p.items.map(\.chatId) == [102, 105, 110])
    #expect(p.text == "Suslik can archive 3 chats you haven't needed")
    #expect(p.items[0].reason == "Trip is over")
    // The Archive already says why for what the organiser put there.
    #expect(s.organiserReason(106) == "Book chosen; nothing open")

    // Archive 2: the week plan unticked stays, and is kept visible from now on.
    await archive(s, exclude: [105])
    #expect(s.lastError == nil)
    #expect(Set(s.archived.map(\.id)).isSuperset(of: [102, 110]))
    #expect(s.chats.contains { $0.id == 105 } && !s.chats.contains { $0.id == 102 })
    #expect(s.isKeptVisible(105) && !s.isKeptVisible(102))
    #expect(s.organiserReason(102) == "Trip is over")
    guard case .note(let n)? = s.organiserCard else { Issue.record("no note card"); return }
    #expect(n.text == "Archived Trip to Golvik, Sample budget" && n.count == 2)

    // Undo: the run's chats are back in the list, without reasons, and the note goes.
    #expect(await s.undoOrganiser() == nil)
    #expect(s.chats.contains { $0.id == 102 } && !s.archived.contains { $0.id == 102 })
    #expect(s.organiserReason(102) == nil && s.organiserReason(106) != nil)
    #expect(s.organiserCard == nil)
  }

  @Test func notNowAndOKPutTheCardAway() async {
    let s = await store()
    s.hideOrganiserPreview()
    #expect(s.organiserCard == nil)
    await archive(s, exclude: [])
    guard case .note? = s.organiserCard else { Issue.record("no note card"); return }
    s.hideOrganiserNote()
    #expect(s.organiserCard == nil)
  }

  @Test func keepVisibleOnAndOff() async {
    let s = await store()
    await s.setKeepVisible(101, true)
    #expect(s.isKeptVisible(101))
    await s.setKeepVisible(101, false)
    #expect(!s.isKeptVisible(101))
  }

  @Test func aServerWithoutTheOrganiserShowsNothing() async {
    let s = await store(organiser: false)
    #expect(s.organiserCard == nil && !s.organiser.enabled)
    await s.setKeepVisible(101, true)
    #expect(!s.isKeptVisible(101) && s.lastError != nil)
  }

  /// As the gateway: a chat in the preview, or archived by Suslik, is never offered for a folder at the same time; it
  /// is offered again once he keeps it. The demo itself has no chat in both.
  @Test func aChatToArchiveIsNotOfferedForAFolder() async throws {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                  backend: DemoBackend(wordDelay: 0, tidy: true, organiser: true), outbox: Outbox(url: nil))
    await s.refresh()
    guard case .preview(let p)? = s.organiserCard else { Issue.record("no preview card"); return }
    let offered = { Set(s.suggestions.flatMap(\.chatIds)) }
    let previewed = Set(p.items.map(\.chatId))
    #expect(offered().isDisjoint(with: previewed), "in the archive preview and offered for a folder: \(offered().intersection(previewed))")
    #expect(!offered().contains(102), "the Golvik trip's Trips suggestion waits while the trip is in the preview")
    #expect(s.suggestions.first { $0.kind == .create }?.chatIds == [104, 109], "the Suppliers folder keeps both its chats")
    #expect(offered().isDisjoint(with: s.archived.map(\.id).filter { s.organiserReason($0) != nil }), "nor what Suslik archived")
    for f in s.folders {
      let similar = try await s.backend.similarChats(folderId: f.id)
      #expect(Set(similar.flatMap(\.chatIds)).isDisjoint(with: previewed), "Find Similar in \(f.title) skips them too")
    }

    // He keeps the Golvik trip (unticks it): its Trips suggestion is offered; what was archived stays held.
    await archive(s, exclude: [102])
    #expect(offered().contains(102))
    #expect(!offered().contains(110) && s.archived.contains { $0.id == 110 })
    // Undo: the archived chats are his list's again, and may be offered.
    #expect(await s.undoOrganiser() == nil)
    #expect(!s.archived.contains { $0.id == 110 })
  }

  // MARK: Archive answers at once (owner: "When I press archive, it must be async.")

  /// The demo server answering approve only once let go (holdOrganiserAnswer).
  func slowStore() async -> (Store, DemoBackend) {
    let b = DemoBackend(wordDelay: 0, organiser: true)
    await b.holdOrganiserAnswer(true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, outbox: Outbox(url: nil))
    await s.refresh()
    return (s, b)
  }

  /// Pressed: the card says "Archiving 2 chats…" in the same moment, while the server has not answered yet; the
  /// chats leave the list for the Archive at once too (ArchiveHold), the kept one stays, and nothing on screen waits.
  @Test func archiveShowsArchivingAtOnceWhileTheServerHasNotAnswered() async throws {
    let (s, b) = await slowStore()
    let task = try #require(s.approveOrganiser(exclude: [105]))
    guard case .archiving(let a, let note)? = s.organiserCard else { Issue.record("no archiving line: \(String(describing: s.organiserCard))"); return }
    #expect(a == OrganiserArchiving.running(2) && a.text == "Archiving 2 chats…" && !a.failed && note == nil)
    #expect(s.organiser.preview == nil && s.isKeptVisible(105), "the preview is gone and the unticked chat kept visible at once")
    #expect(!s.chats.contains { $0.id == 102 } && s.archived.contains { $0.id == 102 }, "in the Archive before the server answers")
    #expect(s.chats.contains { $0.id == 105 }, "the kept chat stays")
    // A second press (or the sheet's Archive twice): nothing more is sent.
    #expect(s.approveOrganiser(exclude: []) == nil)
    await until("the request") { await b.organiserApproves > 0 }
    try await Task.sleep(for: .milliseconds(50))
    #expect(await b.organiserApproves == 1)
    await b.holdOrganiserAnswer(false)
    await task.value
    #expect(s.lastError == nil)
    #expect(s.organiser.archiving?.count == 2, "the server's answer: archiving under way")
    #expect(s.approveOrganiser(exclude: []) == nil, "while the server archives: nothing to send")
  }

  /// The request fails: the card is the preview again, and the reason is shown.
  @Test func aFailedRequestPutsThePreviewBack() async throws {
    let (s, b) = await slowStore()
    await b.setUnreachable(true)
    let before = s.organiser
    let task = try #require(s.approveOrganiser(exclude: [105]))
    guard case .archiving? = s.organiserCard else { Issue.record("no archiving line"); return }
    await b.holdOrganiserAnswer(false)
    await task.value
    #expect(s.organiser == before)
    guard case .preview(let p)? = s.organiserCard else { Issue.record("the preview is not back"); return }
    #expect(p.items.count == 3)
    #expect(s.lastError != nil)
    #expect(!s.organiserApproving, "it can be pressed again")
  }

  /// Stopped half way on the server ("Archived 2 of 12 chats: …"): the card says so; Archive again is Try again.
  @Test func aStoppedArchivingIsTryAgain() async throws {
    let (s, b) = await slowStore()
    var v = s.organiser
    v.preview = nil
    v.note = OrganiserNote(run: 7, count: 2, text: "Archived Trip to Golvik, Week plan")
    v.archiving = OrganiserArchiving(count: 12, done: 2, archived: 2, failed: true, reason: "OpenClaw did not answer", text: "Archived 2 of 12 chats: OpenClaw did not answer")
    s.setOrganiser(v)
    guard case .archiving(let a, let note)? = s.organiserCard else { Issue.record("no line"); return }
    #expect(a.failed && a.text == "Archived 2 of 12 chats: OpenClaw did not answer" && note?.run == 7)
    let task = try #require(s.approveOrganiser(exclude: []), "Try again sends")
    #expect(s.organiser.archiving?.failed == false && s.organiser.archiving?.archived == 2)
    await b.holdOrganiserAnswer(false)
    await task.value
    #expect(await b.organiserApproves == 1)
  }
}
