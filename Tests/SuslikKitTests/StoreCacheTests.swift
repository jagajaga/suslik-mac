import Foundation
import Testing
@testable import SuslikKit

// feature: offline.cache
/// The chats kept between launches: a cold start shows the list, the folders, the favourites and an opened chat's
/// newest messages at once, offline too; then the server's answers replace them.
@MainActor @Suite struct StoreCacheTests {
  static let session = Session(server: "demo", token: "demo", ownerName: "A", botName: "B")

  func file() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString)").appendingPathComponent("store.json")
  }

  /// A launch that kept its chats at [url] after the demo server's list and one opened chat.
  func keptLaunch(at url: URL, open chatId: Int64 = 101) async -> Store {
    let s = Store(session: Self.session, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    s.useKept(url: url)
    await s.refresh()
    await s.loadFavourites()
    await s.open(chatId, markRead: false)
    s.keepNow()
    return s
  }

  /// A launch with the gateway away (every request refused at once: nothing listens on port 9).
  func offlineStore() -> Store {
    Store(session: Self.session, backend: GatewayClient(server: "http://127.0.0.1:9", token: "t"), outbox: Outbox(url: nil))
  }

  @Test func aColdStartShowsTheKeptChatsBeforeTheServerAnswers() async throws {
    let url = file()
    let before = await keptLaunch(at: url)
    #expect(!before.chats.isEmpty)
    let s = offlineStore()
    s.useKept(url: url)
    // At once: no await between restoring and reading.
    #expect(s.chats.map(\.id) == before.chats.map(\.id))
    #expect(s.archived.map(\.id) == before.archived.map(\.id))
    #expect(s.folders == before.folders)
    #expect(s.favourites == before.favourites)
    #expect(s.chatsFreshness.hasData)
  }

  @Test func anOpenedChatShowsItsKeptMessagesOffline() async throws {
    let url = file()
    let before = await keptLaunch(at: url, open: 101)
    let held = try #require(before.messages[101])
    #expect(!held.isEmpty)
    let s = offlineStore()
    s.useKept(url: url)
    await s.open(101, markRead: false)
    #expect(s.messages[101]?.map(\.id) == Array(held.filter { $0.id > 0 }.suffix(StoreSnapshot.keptMessages)).map(\.id))
    #expect(s.lastError == nil, "a chat shown from this Mac's copy is no error")
  }

  @Test func messagesStayOnDiskUntilTheirChatOpensAndSurviveALaunchThatDidNotOpenIt() async throws {
    let url = file()
    _ = await keptLaunch(at: url, open: 101)
    let snap = try JSONDecoder().decode(StoreSnapshot.self, from: Data(contentsOf: url))
    #expect(snap.messages.isEmpty, "the list's file holds no messages: a cold start decodes the list alone")
    #expect(snap.hasOlder["101"] != nil)
    #expect(FileManager.default.fileExists(atPath: StoreSnapshot.messagesFile(101, beside: url).path))
    let s = offlineStore()
    s.useKept(url: url)
    #expect(s.keptMessages.isEmpty, "nothing read before a chat opens")
    s.keepNow()
    let t = offlineStore()
    t.useKept(url: url)
    await t.open(101, markRead: false)
    #expect(!(t.messages[101] ?? []).isEmpty, "still kept after a launch that did not open it")
  }

  @Test func offlineTheListStaysAndTheIndicatorSaysOfflineWithItsAge() async throws {
    let url = file()
    _ = await keptLaunch(at: url)
    let s = offlineStore()
    s.useKept(url: url)
    let shown = s.chats.map(\.id)
    await s.refresh()
    #expect(s.chats.map(\.id) == shown, "a failed refresh never empties the list")
    #expect(s.chatsFreshness.state == .offline)
    // Its age is the kept list's, from when that was kept: exactly the kept file's time, not the time of the failed
    // refresh (a clock bound passed that too, and failed on a busy Mac).
    let keptAt = try JSONDecoder().decode(StoreSnapshot.self, from: Data(contentsOf: url)).savedAt
    if case .offline(let since)? = s.chatsFreshness.indicator { #expect(since == keptAt, "offline since \(since), kept at \(keptAt)") }
    else { Issue.record("expected the offline indicator, got \(String(describing: s.chatsFreshness.indicator))") }
    #expect(s.lastError == nil)
  }

  @Test func theServersListReplacesTheKeptOne() async throws {
    let url = file()
    _ = await keptLaunch(at: url)
    // The kept file says one chat less than the server has: the refresh brings it.
    var snap = try JSONDecoder().decode(StoreSnapshot.self, from: Data(contentsOf: url))
    let dropped = try #require(snap.chats.first)
    snap.chats.removeFirst()
    try JSONEncoder().encode(snap).write(to: url)
    let s = Store(session: Self.session, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    s.useKept(url: url)
    #expect(s.chat(dropped.id) == nil)
    await s.refresh()
    #expect(s.chat(dropped.id) != nil)
    #expect(s.chatsFreshness.state == .fresh)
  }

  @Test func whatIsKeptIsBoundedAndWrittenSoonAfterAChange() async throws {
    let url = file()
    let s = Store(session: Self.session, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    s.keepDelay = .milliseconds(50)
    s.useKept(url: url)
    await s.refresh()
    // Written by itself, without keepNow.
    for _ in 0..<40 where !FileManager.default.fileExists(atPath: url.path) { try await Task.sleep(for: .milliseconds(50)) }
    let snap = try JSONDecoder().decode(StoreSnapshot.self, from: Data(contentsOf: url))
    #expect(snap.chats.count == s.chats.count + s.archived.count)
    // A long chat keeps only its newest messages, and remembers there are older ones.
    let long = (1...200).map { Message(id: Int64($0), chatId: 101, role: $0 % 2 == 0 ? "user" : "assistant", text: "m\($0)", date: Double($0)) }
    s.messages[101] = long
    let cut = s.snapshot()
    #expect(cut.messages["101"]?.count == StoreSnapshot.keptMessages)
    #expect(cut.messages["101"]?.last?.id == 200)
    #expect(cut.hasOlder["101"] == true)
  }
}
