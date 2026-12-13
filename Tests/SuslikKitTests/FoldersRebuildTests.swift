import Foundation
import Testing
@testable import SuslikKit

/// Re-sort chats with AI (FoldersRebuild.swift) on the demo server: running until the server's folders say the sort is
/// over, then done with the suggestions it made, which show where every folder suggestion shows; or why it failed.
@MainActor @Suite struct FoldersRebuildTests {
  func store(_ backend: DemoBackend) async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.start()
    await s.refresh()
    await until("live") { s.live }
    return s
  }

  // feature: chats.folders.rebuild
  @Test func runningUntilTheServerIsDoneThenItsNewSuggestions() async {
    let backend = DemoBackend(wordDelay: 0)
    let s = await store(backend)
    let before = Set(s.suggestions.map(\.id))
    await backend.holdFoldersRebuild(true)
    let run = Task { await s.rebuildFolders() }
    await until("asked") { s.foldersRebuild?.isRunning == true }
    // Never done before the server says so: held, it stays running.
    await never("done while the server still sorts", within: .milliseconds(300)) { s.foldersRebuild?.isRunning != true }
    #expect(FolderView.decode(["building": true]).building, "the server's flag is read")
    await backend.holdFoldersRebuild(false)
    await until("done") { s.foldersRebuild?.isRunning == false }
    let added = Set(s.suggestions.map(\.id)).subtracting(before)
    #expect(!added.isEmpty, "the sort suggested moves, in the folder suggestions")
    #expect(s.foldersRebuild?.phase == .done(newSuggestions: added.count))
    #expect(s.foldersRebuild?.at != nil)
    await run.value
    s.closeFoldersRebuild()
    #expect(s.foldersRebuild == nil)
    s.stop()
  }

  // feature: chats.folders.rebuild
  @Test func aRefusalSaysWhy() async {
    let backend = DemoBackend(wordDelay: 0)
    let s = await store(backend)
    await backend.setUnreachable(true)
    await s.rebuildFolders()
    guard case .failed(let reason)? = s.foldersRebuild?.phase else { Issue.record("not failed: \(String(describing: s.foldersRebuild))"); return }
    #expect(!reason.isEmpty)
    #expect(s.foldersRebuild?.isRunning == false, "it can be asked again")
    s.stop()
  }
}
