import Foundation
import Testing
@testable import SuslikKit

/// A change waiting for the server whose save failed: it stays as it was, in memory, and is not sent until a save has
/// it (a crash would otherwise leave the older item in the file, and it would go again under its own key).
@MainActor @Suite struct MemoryUnsavedTests {
  /// Saves every setting it is sent, in memory.
  final class Server: SectionsBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [String] = []
    var writes: [String] { lock.withLock { sent } }
    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      lock.withLock { sent.append("\(method) \(path)") }
      return Data(#"{"id":"gmail","memory":{"on":true,"priority":"high"}}"#.utf8)
    }
  }

  /// A folder of the test's own. With [blocked] on, a file stands where the queue's folder goes, so no save works; off,
  /// the folder is back with what it held.
  struct Place {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("memory-unsaved-\(UUID().uuidString)", isDirectory: true)
    var dir: URL { root.appendingPathComponent("queue", isDirectory: true) }
    var away: URL { root.appendingPathComponent("away", isDirectory: true) }
    var file: URL { dir.appendingPathComponent("sources.json") }
    init() throws { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    func blocked(_ on: Bool) throws {
      let fm = FileManager.default
      if on {
        try fm.moveItem(at: dir, to: away)
        try Data("x".utf8).write(to: dir)
      } else {
        try fm.removeItem(at: dir)
        try fm.moveItem(at: away, to: dir)
      }
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
  }

  static let list = MemorySourceList(sources: [MemorySource(id: "gmail", label: "Gmail", memory: .init(on: true, priority: .normal)),
                                              MemorySource(id: "slack", label: "Slack", memory: .init(on: true))])

  static func open(_ url: URL, _ account: String = "a1", server: SectionsBackend? = nil) -> MemorySourceCache {
    let c = MemorySourceCache(url: url, account: account, backend: server)
    if c.server == nil { c.show(list) }
    return c
  }

  /// Design rule 2: the save before its first try fails, so nothing is sent; once a save works it goes.
  @Test func aChangeThatCouldNotBeSavedIsNotSentUntilItIs() async throws {
    let p = try Place(), server = Server()
    defer { p.remove() }
    let cache = Self.open(p.file, server: server)
    try p.blocked(true)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    #expect(cache.isPending("gmail", .priority))
    await cache.flush()
    #expect(server.writes.isEmpty && cache.isPending("gmail", .priority) && cache.isUnsaved("gmail", .priority))
    try p.blocked(false)
    await cache.flush()
    #expect(cache.pending.isEmpty && server.writes == ["PUT api/v1/memory/sources/gmail"])
  }

  @Test func theNextSaveKeepsIt() throws {
    let p = try Place()
    defer { p.remove() }
    let cache = Self.open(p.file)
    try p.blocked(true)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    try p.blocked(false)
    #expect(Self.open(p.file).pending.isEmpty)
    cache.enqueue(MemorySourcePending(source: "slack", change: .memory(false)))
    #expect(Self.open(p.file).pending == cache.pending && cache.pending.count == 2)
  }

  /// Only what the last save that worked did not have is said to be unsaved, until a save has it.
  @Test func onlyWhatIsNotSavedIsSaidToBe() throws {
    let p = try Place()
    defer { p.remove() }
    let cache = Self.open(p.file)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .memory(false)))
    #expect(!cache.isUnsaved("gmail", .memory) && !Self.open(p.file).isUnsaved("gmail", .memory))
    let reopened = Self.open(p.file)
    try p.blocked(true)
    reopened.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    reopened.enqueue(try #require(MemorySourcePending(source: "gmail", action: .feedNow)))
    #expect(reopened.isUnsaved("gmail", .priority) && reopened.isUnsaved("gmail", .feedNow) && !reopened.isUnsaved("gmail", .memory))
    #expect(!reopened.isUnsaved("slack", .priority) && !reopened.isUnsaved("gmail", .backup))
    try p.blocked(false)
    reopened.enqueue(MemorySourcePending(source: "slack", change: .memory(false)))
    #expect(reopened.pending.allSatisfy { !reopened.isUnsaved($0.source, $0.kind) } && reopened.pending.count == 4)
    #expect(Self.open(p.file).pending == reopened.pending)
  }

  /// A newer choice whose save failed is the unsaved one. As before, the older one is still in the file.
  @Test func aNewerChoiceThatIsNotSavedIsSaidToBe() async throws {
    let p = try Place(), server = Server()
    defer { p.remove() }
    let cache = Self.open(p.file, server: server)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.low)))
    try p.blocked(true)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    #expect(cache.isUnsaved("gmail", .priority) && cache.pending.map(\.text) == ["high"])
    await cache.flush()
    #expect(server.writes.isEmpty && cache.isUnsaved("gmail", .priority), "not on disk: not sent")
    try p.blocked(false)
    #expect(Self.open(p.file).pending.map(\.text) == ["low"])
    await cache.flush()
    #expect(server.writes.count == 1 && cache.pending.isEmpty && !cache.isUnsaved("gmail", .priority))
  }

  /// Kept in memory only (the demo): nothing is meant to be saved. Another account starts with nothing to say.
  @Test func nothingIsSaidWithoutAFileOrForAnotherAccount() throws {
    let p = try Place()
    defer { p.remove() }
    let demo = MemorySourceCache(url: nil)
    demo.show(Self.list)
    demo.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    #expect(demo.isPending("gmail", .priority) && !demo.isUnsaved("gmail", .priority))
    let cache = Self.open(p.file)
    try p.blocked(true)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    #expect(cache.isUnsaved("gmail", .priority))
    let other = Self.open(p.file, "b2")
    #expect(other.pending.isEmpty && !other.isUnsaved("gmail", .priority))
  }

  /// A file that cannot be read opens empty and goes aside (never over one already aside), never read back.
  @Test(arguments: ["", "not json", #"{"account":"a1","pending":[{"source":"gmail","kind":"later","at":1000}]}"#])
  func aFileThatCannotBeReadIsMovedAside(_ text: String) throws {
    let p = try Place()
    defer { p.remove() }
    let aside1 = p.dir.appendingPathComponent("sources.json.unreadable-1")
    try Data("an older one".utf8).write(to: aside1)
    try Data(text.utf8).write(to: p.file)
    let cache = Self.open(p.file)
    #expect(cache.pending.isEmpty && !FileManager.default.fileExists(atPath: p.file.path))
    #expect(try String(contentsOf: aside1, encoding: .utf8) == "an older one")
    #expect(try Data(contentsOf: p.dir.appendingPathComponent("sources.json.unreadable-2")) == Data(text.utf8))
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    #expect(Self.open(p.file).pending == cache.pending)
    #expect(try JSONDecoder().decode(MemorySourceCache.Saved.self, from: Data(contentsOf: p.file)).account == "a1")
  }
}
