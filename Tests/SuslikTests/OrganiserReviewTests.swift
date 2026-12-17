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
    await until("the request") { await b.organiserApproves > 0 }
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
    await until("the request") { await b.organiserApproves > 0 }
    #expect(await b.organiserExcludes == [[105, 108]])
    #expect(s.tidyNowUndo?.count == 3, "Archived 3 chats")
  }

  /// The title counts what Archive archives: the same N as the button, live as Keep goes on and off.
  @Test func theTitleFollowsKeep() async throws {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                  backend: DemoBackend(wordDelay: 0, organiser: true), outbox: Outbox(url: nil))
    await s.refresh()
    await s.tidyChatsNow()?.value
    let items = try #require(s.organiser.preview?.items)
    for kept in [[], [105], [105, 108], Set(items.map(\.chatId))] as [Set<Int64>] {
      let n = OrganiserReview.archiving(items, kept: kept)
      #expect(OrganiserReview.heading(items, kept: kept) == "Archive \(n) chats?" || (n == 1 && OrganiserReview.heading(items, kept: kept) == "Archive 1 chat?"))
      #expect(OrganiserReview.action(archiving: n) == "Archive \(n)")
    }
    #expect(OrganiserReview.heading(items, kept: [105]) == "Archive 4 chats?")
    // The sheet uses them, not the server's title (which says it before any Keep).
    let src = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikUI/OrganiserViews.swift"), encoding: .utf8)
    #expect(src.contains("SecretsSheet(title: Self.heading(items, kept: kept, folders: folders)"))
    #expect(src.contains("action: Self.action(archiving: n, folders: folders)"))
  }

  /// With the folder part the title and the button say it; off, they are as without it.
  @Test func theTitleAndButtonSayTheFolders() async throws {
    let one = [OrganiserItem(chatId: 1, title: "Old trip", reason: "Trip is over"), OrganiserItem(chatId: 2, title: "Tax", reason: "Filed")]
    #expect(OrganiserReview.heading(one, kept: [], folders: true) == "Archive 2 chats and tidy folders?")
    #expect(OrganiserReview.heading(one, kept: [1, 2], folders: true) == "Tidy your folders?")
    #expect(OrganiserReview.heading([], kept: [], folders: false) == "Tidy your folders?")
    #expect(OrganiserReview.action(archiving: 2, folders: true) == "Archive 2 and Tidy")
    #expect(OrganiserReview.action(archiving: 0, folders: true) == "Tidy Folders")
    #expect(OrganiserReview.action(archiving: 2, folders: false) == "Archive 2")
    #expect(TidyNowUndoNotice.words(TidyNowUndo(id: 1, count: 2)) == "Archived 2 chats")
    #expect(TidyNowUndoNotice.words(TidyNowUndo(id: 1, count: 5, folders: true)) == "Archived 5 chats, tidied folders")
    #expect(TidyNowUndoNotice.words(TidyNowUndo(id: 1, count: 0, folders: true)) == "Tidied your folders")
  }

  /// "last opened Oct 31" never breaks across lines: no breaking space after "opened" or inside the day.
  @Test func lastOpenedHoldsTogether() throws {
    let now = Date(timeIntervalSince1970: 1_795_000_000)
    let line = try #require(OrganiserReview.lastOpened(now.timeIntervalSince1970 - 40 * 86_400, now: now))
    #expect(line.hasPrefix("last\u{00A0}opened\u{00A0}"), "\(line.unicodeScalars.map { String($0.value, radix: 16) })")
    #expect(!line.unicodeScalars.contains { $0 == " " || $0 == "\n" }, "a breaking space in \(line.unicodeScalars.map { String($0.value, radix: 16) })")
    #expect(line.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }, "the day is in it")
    #expect(OrganiserReview.lastOpened(0) == nil)
  }
}
