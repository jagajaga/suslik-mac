import Foundation
import Testing
@testable import SuslikKit

/// Tidy Chats Now and the auto-archive level (Organiser.swift), on the demo server: the sheet's states, Archive with
/// some kept (what goes to the server), "Archived N chats" with Undo (POST /undo {job: true}, only once the approval
/// reached the server), and the level setting. Demo at Normal: 104 Chat B (reference), 102 Trip to Golvik, 105 Week
/// plan, 110 Sample budget, 108 Chat A + Chat B. feature: chats.tidy_now, chats.auto_archive_level
@MainActor @Suite struct TidyNowTests {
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

  @Test func decodesTheTidyAndLevelFields() throws {
    let json = """
      {"enabled": true, "level": "normal", "undoRun": 7,
       "levels": [{"id": "gentle", "title": "Gentle", "detail": "Only chats that are clearly done"}, {"id": "normal"}],
       "preview": {"count": 1, "manual": true, "title": "Archive 1 chat?", "text": "Archive 1 chat?",
                   "items": [{"chatId": 4, "title": "Old notes", "reason": "Not opened for a month", "code": "faded", "reference": true}]}}
      """
    let v = try #require(OrganiserView.decode(Data(json.utf8)))
    #expect(v.level == "normal" && v.undoRun == 7)
    #expect(v.levels == [OrganiserLevel(id: "gentle", title: "Gentle", detail: "Only chats that are clearly done"),
                         OrganiserLevel(id: "normal", title: "normal", detail: "")])
    #expect(v.preview?.manual == true && v.preview?.title == "Archive 1 chat?")
    #expect(v.preview?.items.first?.code == "faded" && v.preview?.items.first?.reference == true)
    #expect(OrganiserView.decode(try JSONEncoder().encode(v)) == v)
    // An older server: none of it, nothing breaks.
    let old = try #require(OrganiserView.decode(Data(#"{"enabled": true, "preview": {"items": [{"chatId": 1}]}}"#.utf8)))
    #expect(old.level == "" && old.levels.isEmpty && old.undoRun == nil && old.preview?.manual == false && old.preview?.items[0].reference == false)
  }

  @Test func tidyLooksThenShowsTheChatsToReview() async throws {
    let (s, b) = await store()
    await b.holdOrganiserTidy(true)
    let task = try #require(s.tidyChatsNow())
    #expect(s.tidyNow == .looking, "the sheet opens at once, looking")
    #expect(s.tidyChatsNow() == nil, "pressed again while it looks: nothing more is sent")
    await b.holdOrganiserTidy(false)
    await task.value
    #expect(await b.organiserTidies == 1)
    #expect(s.tidyNow == .review)
    let p = try #require(s.organiser.preview)
    #expect(p.manual && p.title == "Archive 5 chats?")
    #expect(p.items.map(\.chatId) == [104, 102, 105, 110, 108], "the reference chat first, then the most recently used")
    #expect(p.items.filter(\.reference).map(\.chatId) == [104])
    #expect(s.tidyNowUndo == nil, "nothing archived before he approves")
    s.closeTidyNow()
    #expect(s.tidyNow == nil)
  }

  @Test func nothingToTidy() async throws {
    let (s, _) = await store()
    await s.setOrganiserLevel("gentle")
    await s.tidyChatsNow()?.value
    #expect(s.organiser.preview?.items.map(\.chatId) == [102, 105, 110])
    await s.approveOrganiser(exclude: [])?.value
    await until("archived") { await s.refresh(); return s.organiser.archiving == nil }
    await s.tidyChatsNow()?.value
    #expect(s.tidyNow == .nothing)
    #expect(s.organiser.preview == nil)
  }

  @Test func aServerWithoutTheOrganiserSaysWhy() async throws {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                  backend: DemoBackend(wordDelay: 0, organiser: false), outbox: Outbox(url: nil))
    await s.tidyChatsNow()?.value
    guard case .failed(let why)? = s.tidyNow else { Issue.record("not failed: \(String(describing: s.tidyNow))"); return }
    #expect(!why.isEmpty)
  }

  @Test func archiveSendsTheKeptAsExcludedAndOffersUndo() async throws {
    let (s, b) = await store()
    await s.tidyChatsNow()?.value
    await s.approveOrganiser(exclude: [105, 104])?.value
    #expect(await b.organiserExcludes == [[104, 105]], "the kept chats, in the preview's order, and nothing else")
    #expect(s.tidyNowUndo?.count == 3, "Archived 3 chats")
    #expect(TidyNowUndo.lasts == .seconds(10))
    #expect(s.isKeptVisible(105) && s.isKeptVisible(104))
  }

  @Test func undoPutsBackTheRunAfterTheApprovalReachedTheServer() async throws {
    let (s, b) = await store()
    await s.tidyChatsNow()?.value
    await b.holdOrganiserAnswer(true) // the approval has not reached the server yet
    s.approveOrganiser(exclude: [105])
    #expect(s.tidyNowUndo?.count == 4)
    let undo = Task { await s.undoTidyNow() }
    try await Task.sleep(for: .milliseconds(100))
    #expect(s.tidyNowUndo == nil, "the notice goes at once")
    #expect(await b.organiserJobUndos == 0, "Undo waits for the approval: else it would put back an earlier run")
    await b.holdOrganiserAnswer(false)
    await undo.value
    #expect(await b.organiserJobUndos == 1)
    await until("all back") { await s.refresh(); return s.organiser.archiving == nil }
    for id in [102, 104, 108, 110] as [Int64] { #expect(!s.archived.contains { $0.id == id }, "\(id) is back in the list") }
    #expect(s.chats.contains { $0.id == 102 })
  }

  @Test func theFirstRunsPreviewHasNoUndoNotice() async throws {
    let (s, _) = await store()
    #expect(s.organiser.preview?.manual == false)
    await s.approveOrganiser(exclude: [])?.value
    #expect(s.tidyNowUndo == nil, "its note with Undo says it")
  }

  @Test func theUndoNoticeGoesOnlyForItself() async throws {
    let (s, _) = await store()
    await s.tidyChatsNow()?.value
    await s.approveOrganiser(exclude: [])?.value
    let id = try #require(s.tidyNowUndo?.id)
    s.dismissTidyNowUndo(id + 1)
    #expect(s.tidyNowUndo != nil, "an older notice's time up does not take a newer one")
    s.dismissTidyNowUndo(id)
    #expect(s.tidyNowUndo == nil)
  }

  @Test func levelIsSetAndPutBackWhenRefused() async throws {
    let (s, b) = await store()
    #expect(s.organiser.level == "normal")
    #expect(s.organiser.levels.map(\.id) == ["gentle", "normal", "aggressive"])
    await s.setOrganiserLevel("aggressive")
    #expect(await b.organiserLevelSets == ["aggressive"])
    #expect(s.organiser.level == "aggressive" && s.organiserLevelProblem == nil)
    await s.setOrganiserLevel("aggressive")
    #expect(await b.organiserLevelSets == ["aggressive"], "the one already set: nothing sent")
    await s.setOrganiserLevel("reckless")
    #expect(s.organiser.level == "aggressive", "refused: put back")
    #expect(s.organiserLevelProblem != nil)
  }
}

extension OfflineNetworkTests {
  /// What the gateway client sends for them (the server's contract, docs/API.md "Chat organiser").
  @MainActor @Suite struct OrganiserWireTests {
    nonisolated static func serve(_ r: URLRequest) -> (Int, Data, [String: String]) {
      (200, Data(#"{"enabled": true, "level": "gentle"}"#.utf8), [:])
    }

    @Test func tidyUndoJobAndLevel() async throws {
      NetStub.reset(.serve(Self.serve))
      let c = NetStub.client()
      _ = try await c.tidyOrganiser()
      _ = try await c.undoOrganiserJob()
      _ = try await c.setOrganiserLevel("aggressive")
      let rs = NetStub.requests
      #expect(rs.map { "\($0.httpMethod ?? "") \($0.url!.path)" } ==
              ["POST /app/api/v1/organiser/tidy", "POST /app/api/v1/organiser/undo", "PUT /app/api/v1/organiser/level"])
      func body(_ r: URLRequest) -> NSDictionary? { r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary } }
      #expect(body(rs[1]) == ["job": true] as NSDictionary)
      #expect(body(rs[2]) == ["level": "aggressive"] as NSDictionary)
    }
  }
}
