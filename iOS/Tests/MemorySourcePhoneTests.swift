import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A Memory source's page on the iPhone (the Mac's MemorySourceSheet, pushed), on the demo backend.
@MainActor @Suite struct MemorySourcePhoneTests {
  // feature: memory.sources.settings
  /// What the page offers for Telegram (from-date, priority, what it includes, Remove from Memory), and each change it
  /// sends: a day to remember from, a priority, and the removal, which turns feeding off at once.
  @Test func settingsAreOfferedAndSent() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let list = try #require(try await demo.memorySources())
    let t = try #require(list["telegram"])
    #expect(t.showsMemory)
    #expect(t.memory?.sinceOffered == true, "Remember from")
    #expect(t.memory?.priority != nil, "Priority")
    #expect(!t.included.isEmpty, "What's Included")
    #expect(t.offersRemove, "Remove from Memory")

    let e = MemorySourceEditor(source: t, backend: demo)
    await e.set(.since("2020-01-01"))
    #expect(e.source.memory?.since == "2020-01-01" && e.failure == nil)
    await e.set(.priority(.low))
    #expect(e.source.memory?.priority == .low)
    #expect(try await demo.memorySource("telegram").memory?.priority == .low, "the server has it")
    await e.set(.since(nil))
    #expect(e.source.memory?.since == nil, "Everything again")

    await e.act(.remove)
    #expect(e.source.removing && e.source.memory?.on == false)
    // While it is removed, the page's Feed Now says why it cannot run.
    #expect(MemorySourceSheet.cannotRun(.feedNow, e.source, offline: false) != nil)
  }
}
