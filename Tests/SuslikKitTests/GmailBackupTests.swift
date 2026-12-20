import Foundation
import Testing
@testable import SuslikKit

@Suite struct GmailBackupTests {
  @Test func switchOnlyOneAccount() throws {
    var demo = DemoMemorySources()
    let path = "api/v1/memory/sources/gmail"
    let before = try MemorySource.parse(demo.handle("GET", path, body: nil, health: nil, now: Date()))
    let change = MemorySourceChange.backupAccount(label: "home", enabled: false)
    let request = try #require(change.body["backupAccount"] as? [String: Any])
    #expect(request["label"] as? String == "home")
    #expect(request["enabled"] as? Bool == false)
    let data = try JSONSerialization.data(withJSONObject: change.body)
    let result = try MemorySource.parse(demo.handle("PUT", path, body: data, health: nil, now: Date()))
    #expect(result.backup?.accountChoices?.map(\.enabled) == [false, true])
    #expect(result.backup?.accounts == ["me@example.org", "work@example.com"])
    #expect(result.backup?.on == before.backup?.on)
    #expect(change.applied(to: before).backup?.accountChoices == result.backup?.accountChoices)
    #expect(MemorySourcePending.value(.backupAccount, of: result, account: "home") == "off")
    #expect(MemorySourcePending.value(.backupAccount, of: result, account: "work") == "on")
  }

  @MainActor @Test func switchesRoundTripWithAndWithoutCache() async throws {
    for cached in [false, true] {
      let demo = DemoBackend(wordDelay: 0)
      let list = try #require(try await demo.memorySources())
      let cache = cached ? MemorySourceCache(url: nil) : nil
      cache?.show(list)
      let editor = MemorySourceEditor(source: try #require(list["gmail"]), backend: demo, cache: cache)
      await editor.set(.backupAccount(label: "home", enabled: false))
      #expect(editor.source.backup?.accountChoices?.map(\.enabled) == [false, true])
      await editor.set(.backupAccount(label: "work", enabled: false))
      await editor.set(.backupAccount(label: "home", enabled: true))
      #expect(editor.failure == nil)
      let fresh = try await demo.memorySource("gmail")
      #expect(fresh.backup?.accountChoices?.map(\.enabled) == [true, false])
      #expect(fresh.backup?.accounts == ["me@example.org", "work@example.com"])
    }
  }

  @MainActor @Test func unsavedChangeOnlyMarksItsOwnAccount() async throws {
    let blocked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data("x".utf8).write(to: blocked)
    defer { try? FileManager.default.removeItem(at: blocked) }
    let demo = DemoBackend(wordDelay: 0)
    let list = try #require(try await demo.memorySources())
    let cache = MemorySourceCache(url: blocked.appendingPathComponent("sources.json"), account: "test")
    cache.show(list, offline: true)
    let editor = MemorySourceEditor(source: try #require(list["gmail"]), backend: demo, cache: cache)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .backupAccount(label: "home", enabled: false)))
    #expect(editor.isUnsaved(.backupAccount, account: "home"))
    #expect(editor.isPending(.backupAccount, account: "home"))
    #expect(!editor.isUnsaved(.backupAccount, account: "work"))
    #expect(!editor.isPending(.backupAccount, account: "work"))
    #expect(!editor.isUnsaved(.backup))
  }

  @Test func independentQueuedSwitches() throws {
    func pending(_ label: String, _ enabled: Bool) -> MemorySourcePending {
      MemorySourcePending(source: "gmail", change: .backupAccount(label: label, enabled: enabled))
    }
    let item = pending("home", false)
    #expect(item.slot != pending("work", false).slot)
    #expect(item.slot == pending("home", true).slot)
    let restored = try JSONDecoder().decode(MemorySourcePending.self, from: JSONEncoder().encode(item))
    #expect(restored.change == .backupAccount(label: "home", enabled: false))
  }

  @Test func olderServerKeepsList() throws {
    let source = try MemorySource.parse(Data(#"{"id":"gmail","backup":{"on":true,"accounts":["me@example.org"]}}"#.utf8))
    #expect(source.backup?.accounts == ["me@example.org"])
    #expect(source.backup?.accountChoices == nil)
  }
}
