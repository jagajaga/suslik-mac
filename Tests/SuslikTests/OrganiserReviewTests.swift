import Foundation
import Testing
@testable import SuslikKit
@testable import SuslikUI

/// The review sheet's Archive closes the sheet in the same moment, whatever the server does (owner: "When
/// I press archive, it must be async."): here the server never answers. feature: chats.folders.suggestions
@MainActor @Suite struct OrganiserReviewTests {
  @Test func archiveClosesTheSheetWithoutWaitingForTheServer() async throws {
    let b = DemoBackend(wordDelay: 0, organiser: true)
    await b.holdOrganiserAnswer(true) // the server never answers here
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, outbox: Outbox(url: nil))
    await s.refresh()
    #expect(s.organiser.preview?.items.count == 3)
    var closed = false
    OrganiserReview.archive(s, kept: [105]) { closed = true }
    #expect(closed, "the sheet closed while the server has not answered")
    #expect(s.organiser.archiving?.text == "Archiving 2 chats…")
    // The request goes in the background (a busy CI machine may take a while to run it).
    for _ in 0..<1000 where await b.organiserApproves == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await b.organiserApproves == 1, "the request went")
  }

  /// Keep on a row leaves that chat out of the archiving: "Archive N" counts one less, and the request's exclude list is
  /// exactly the kept chats (feature: chats.tidy_now).
  @Test func keepIsWhatTheServerIsToldToLeaveOut() async throws {
    let b = DemoBackend(wordDelay: 0, organiser: true)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, outbox: Outbox(url: nil))
    await s.refresh()
    await s.tidyChatsNow()?.value
    let items = try #require(s.organiser.preview?.items)
    #expect(OrganiserReview.archiving(items, kept: []) == 5)
    #expect(OrganiserReview.archiving(items, kept: [105, 108]) == 3)
    var closed = false
    OrganiserReview.archive(s, kept: [105, 108]) { closed = true }
    #expect(closed)
    for _ in 0..<1000 where await b.organiserApproves == 0 { try await Task.sleep(for: .milliseconds(10)) }
    #expect(await b.organiserExcludes == [[105, 108]])
    #expect(s.tidyNowUndo?.count == 3, "Archived 3 chats")
  }
}
