import Foundation
import Testing
@testable import SuslikKit

/// The chat organiser (Organiser.swift): the view as the gateway sends it, and the demo's flow the apps show: the
/// preview's card, Archive N with some unticked (they become Keep visible), the note with Undo, the Archive's reasons.
/// Demo preview: 102 Trip to Golvik, 105 Week plan, 110 Sample budget, 109 Supplier shortlist; 106 Book club archived.
@MainActor @Suite struct OrganiserTests {
  func store(organiser: Bool = true) async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                  backend: DemoBackend(wordDelay: 0, organiser: organiser), outbox: Outbox(url: nil))
    await s.refresh()
    return s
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
    // Kept and read back the same.
    #expect(OrganiserView.decode(try JSONEncoder().encode(v)) == v)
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
    #expect(p.items.map(\.chatId) == [102, 105, 110, 109])
    #expect(p.text == "Suslik can archive 4 chats you haven't needed")
    #expect(p.items[0].reason == "Trip is over")
    // The Archive already says why for what the organiser put there.
    #expect(s.organiserReason(106) == "Book chosen; nothing open")

    // Archive 3: the week plan unticked stays, and is kept visible from now on.
    #expect(await s.approveOrganiser(exclude: [105]) == nil)
    #expect(Set(s.archived.map(\.id)).isSuperset(of: [102, 110, 109]))
    #expect(s.chats.contains { $0.id == 105 } && !s.chats.contains { $0.id == 102 })
    #expect(s.isKeptVisible(105) && !s.isKeptVisible(102))
    #expect(s.organiserReason(102) == "Trip is over")
    guard case .note(let n)? = s.organiserCard else { Issue.record("no note card"); return }
    #expect(n.text == "Archived Trip to Golvik, Sample budget + 1" && n.count == 3)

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
    _ = await s.approveOrganiser(exclude: [])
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
}
