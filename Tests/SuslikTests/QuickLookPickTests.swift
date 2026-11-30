import Foundation
import Testing
import SuslikKit
@testable import SuslikUI

// feature: chat.files
/// Quick Look shows the file he clicked. Before: a message's pictures were matched by their place in the whole list,
/// applied to the shorter list of the ones that loaded, so when A failed, a click on B showed C; in Files, a selection
/// reloaded under the click (a new date) showed its first file; and a slow, older click could land after a newer one.
@MainActor
@Suite struct QuickLookPickTests {
  static let a = URL(fileURLWithPath: "/tmp/a.png"), b = URL(fileURLWithPath: "/tmp/b.png"), c = URL(fileURLWithPath: "/tmp/c.png")

  @Test func theClickedFileIsShownWhenAnEarlierOneFailed() throws {
    // A did not load: B and C did.
    let picked = try #require(QuickLookPick.pick(clicked: "B", loaded: [("B", Self.b), ("C", Self.c)]))
    #expect(picked.shown == Self.b)
    #expect(picked.items == [Self.b, Self.c])
    let last = try #require(QuickLookPick.pick(clicked: "C", loaded: [("B", Self.b), ("C", Self.c)]))
    #expect(last.shown == Self.c)
  }

  @Test func nothingIsShownWhenTheClickedFileFailed() {
    #expect(QuickLookPick.pick(clicked: "B", loaded: [("A", Self.a), ("C", Self.c)]) == nil)
  }

  static func file(_ id: String, date: TimeInterval = 0) -> FileItem {
    FileItem(fileId: id, name: "\(id).pdf", mimeType: "application/pdf", size: 1, kind: "document", chatId: 1, chatTitle: "",
             messageId: 1, date: date, from: "owner")
  }

  @Test func aSelectionShowsTheClickedFileEvenAfterAReloadChangedIt() throws {
    let selected = [Self.file("A"), Self.file("B", date: 2)]
    let clicked = Self.file("B", date: 1)   // the tile's copy, from before the reload
    let group = QuickLookPick.group(clicked: clicked, selected: selected)
    #expect(group.map(\.fileId) == ["A", "B"])
    #expect(QuickLookPick.index(of: clicked, in: group) == 1)
  }

  @Test func aClickOutsideTheSelectionShowsThatFileAlone() {
    let selected = [Self.file("A"), Self.file("B")]
    #expect(QuickLookPick.group(clicked: Self.file("C"), selected: selected).map(\.fileId) == ["C"])
    // One selected file, or a selection whose files the filters now hide, is not a group either.
    #expect(QuickLookPick.group(clicked: Self.file("A"), selected: [Self.file("A")]).map(\.fileId) == ["A"])
    #expect(QuickLookPick.group(clicked: Self.file("B"), selected: []).map(\.fileId) == ["B"])
  }

  @Test func onlyTheLatestClickCounts() {
    var requests = QuickLookRequests()
    let first = requests.begin()
    let second = requests.begin()
    #expect(!requests.isLatest(first))
    #expect(requests.isLatest(second))
  }

  /// End to end through FileCache, with files on this Mac ("local:" ids need no server): the first picture is gone.
  @Test func loadingAMessageSkipsAMissingFileWithoutMovingTheOthers() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("quicklook-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let b = dir.appendingPathComponent("b.png"), c = dir.appendingPathComponent("c.png")
    try Data([1]).write(to: b); try Data([2]).write(to: c)
    let gone = Attachment(fileId: "local:" + dir.appendingPathComponent("a.png").path, name: "a.png", mimeType: "image/png")
    let files = [gone, Attachment(fileId: "local:" + b.path, name: "b.png", mimeType: "image/png"),
                 Attachment(fileId: "local:" + c.path, name: "c.png", mimeType: "image/png")]
    let picked = try #require(await QuickLookPick.load(files, clicked: files[1].fileId, backend: DemoBackend(wordDelay: 0)))
    #expect(picked.shown == b)
    #expect(picked.items == [b, c])
    #expect(await QuickLookPick.load(files, clicked: gone.fileId, backend: DemoBackend(wordDelay: 0)) == nil)
  }
}
