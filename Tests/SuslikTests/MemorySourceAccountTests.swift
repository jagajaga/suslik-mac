import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: memory.sources
/// Each account keeps its Memory source changes in its own folder (AccountFiles), never in one file for every login:
/// another account's saves never touch them, and signing out removes them with the folder.
@MainActor @Suite struct MemorySourceAccountTests {
  static let list = MemorySourceList(sources: [MemorySource(id: "gmail", label: "Gmail", memory: .init(on: true, priority: .normal))])

  @Test func eachAccountHasItsOwnFile() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("memory-accounts-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let a = Session(server: "https://gw.example.test/app", token: "token-a", ownerName: "Alex", botName: "Bot")
    let b = Session(server: "https://gw.example.test/app", token: "token-b", ownerName: "Alex", botName: "Bot")
    let backend = DemoBackend(wordDelay: 0)
    let ca = AppModel.memorySources(root: root, session: a, backend: backend, keep: true)
    ca.show(Self.list)
    ca.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    let cb = AppModel.memorySources(root: root, session: b, backend: backend, keep: true)
    #expect(cb.pending.isEmpty)
    cb.show(Self.list)
    cb.enqueue(MemorySourcePending(source: "gmail", change: .priority(.low)))
    let again = AppModel.memorySources(root: root, session: a, backend: backend, keep: true)
    #expect(again.pending.map(\.text) == ["high"], "B's saves never touch A's")
    #expect(FileManager.default.fileExists(atPath: AccountFiles(root: root, session: a).memorySources.path))
    AccountFiles(root: root, session: a).remove()
    #expect(AppModel.memorySources(root: root, session: a, backend: backend, keep: true).pending.isEmpty, "gone with the folder")
    #expect(AppModel.memorySources(root: root, session: b, backend: backend, keep: true).pending.map(\.text) == ["low"])
  }
}
