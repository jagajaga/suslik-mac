import AppKit
import SwiftUI
import Synchronization
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: offline.cache
/// A cold start draws what this Mac kept, offline as online: the chat list of a heavy account (300 chats, the newest 60
/// messages of 40 of them) in the first frame, within a budget of the main thread's own work (the Mac builder's measured times,
/// see the numbers this prints, with room for a busy CI Mac); and the Inbox from its kept answer while the gateway has
/// not answered (it never does here). The Inbox is shown after hops between the main thread and the others, where
/// other suites' work comes first on a busy Mac (3-5 ms alone, 41 s once beside them), so it is checked by what it
/// waited for, not by the clock: a change that makes the start wait for the network again fails here.
extension DemoServerTests {
@MainActor @Suite struct ColdStartTests {
  /// Milliseconds: from making the store to the list drawn (all on the main thread, no wait between).
  static let chatListBudget = 600.0

  static let session = Session(server: "http://127.0.0.1:9", token: "cold", ownerName: "Alex", botName: "Суслик")

  static func heavySnapshot() -> StoreSnapshot {
    let chats = (1...300).map { i -> Chat in
      var c = Chat(id: Int64(i), title: "Chat number \(i) about item \(i % 17)", updatedAt: Double(1_760_000_000 - i * 600), unreadCount: i % 5 == 0 ? 2 : 0)
      c.lastMessage = Message(id: Int64(i * 1000), chatId: Int64(i), role: "assistant", text: "The last answer in chat \(i), two lines long so the preview wraps once.",
                              date: c.updatedAt)
      return c
    }
    var messages: [String: [Message]] = [:]
    for i in 1...40 {
      messages[String(i)] = (1...60).map { k in
        Message(id: Int64(i * 1000 - 60 + k), chatId: Int64(i), role: k % 2 == 0 ? "user" : "assistant",
                text: String(repeating: "Words of message \(k) in chat \(i). ", count: 1 + k % 6), date: Double(1_760_000_000 - i * 600 - (60 - k) * 30))
      }
    }
    return StoreSnapshot(savedAt: Date().addingTimeInterval(-300), chats: chats, folders: [], suggestions: [], favourites: [], messages: messages,
                         hasOlder: Dictionary(uniqueKeysWithValues: (1...40).map { (String($0), true) }))
  }

  /// The chat list of a store made from [url], drawn in a window; the milliseconds it took.
  static func drawList(_ url: URL) async -> (ms: Double, store: Store, ink: Double) {
    let t0 = ContinuousClock.now
    let store = Store(session: session, backend: GatewayClient(server: session.server, token: session.token), outbox: Outbox(url: nil))
    store.useKept(url: url)
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: SidebarView(store: store, selection: .constant(nil), chosen: .constant([]), place: .constant(.all),
                                                   finder: SearchPaletteModel(backend: store.backend, presentation: .list))
      .frame(width: 320, height: 700))
    host.frame = NSRect(x: 0, y: 0, width: 320, height: 700)
    w.contentView = host
    host.layoutSubtreeIfNeeded()
    w.displayIfNeeded()
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: rep)
    let d = ContinuousClock.now - t0
    w.close()
    return (Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15, store, Offscreen.ink(rep, in: CGRect(x: 0, y: 100, width: 320, height: 500)))
  }

  @Test func theKeptChatListIsDrawnWithinItsBudget() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cold-\(UUID().uuidString)/store.json")
    Store.write(Self.heavySnapshot(), to: url)
    // SwiftUI's own first use in this process is not the app's start: once untimed.
    _ = await Self.drawList(url)
    var runs: [Double] = []
    for _ in 0..<3 {
      let (ms, store, ink) = await Self.drawList(url)
      #expect(store.chats.count == 300)
      #expect(ink > 0.01, "the list is drawn, not blank")
      runs.append(ms)
    }
    let best = runs.min() ?? .infinity
    print("cold start: kept chat list drawn in \(runs.map { Int($0) }) ms (budget \(Int(Self.chatListBudget)))")
    #expect(best < Self.chatListBudget, "the kept chat list took \(Int(best)) ms, over its \(Int(Self.chatListBudget)) ms budget")
  }

  @Test func theKeptInboxIsShownWithoutWaitingForTheServer() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cold-inbox-\(UUID().uuidString)", isDirectory: true)
    let items = (0..<200).map { i in #"{"id":"n\#(i)","title":"Notification \#(i)","body":"Something to read, number \#(i).","createdAt":\#(1_760_000_000 - i * 60)}"# }
    ResponseCache(dir: dir).put("api/v1/inbox?limit=200", body: Data(#"{"items":[\#(items.joined(separator: ","))]}"#.utf8), etag: #"W/"1""#)
    // No time limit runs out within the test: only what is kept can show the Inbox.
    let never = GatewayClient.Timeouts(read: 3600, connect: 3600, mutation: 3600, transfer: 3600)
    var runs: [Double] = []
    for _ in 0..<3 {
      // A gateway that never answers: what is kept must not wait for it.
      DemoServer.mode(.hang)
      let gw = GatewayClient(server: Self.session.server, token: "t", protocols: [DemoServer.self], cache: ResponseCache(dir: dir), timeouts: never)
      let store = Store(session: Self.session, backend: gw, outbox: Outbox(url: nil))
      let sections = Sections(store: store)
      let t0 = ContinuousClock.now
      let ended = Mutex(false)
      let load = Task { await sections.loadInbox(); ended.withLock { $0 = true } }
      // A load that waited for the server would wait the hour: a minute without the Inbox is that.
      while sections.inbox.isEmpty, ContinuousClock.now - t0 < .seconds(60) { try await Task.sleep(for: .milliseconds(5)) }
      let d = ContinuousClock.now - t0
      #expect(sections.inbox.count == 200, "the kept Inbox was not shown while the server had not answered")
      #expect(!ended.withLock { $0 }, "the load ended: something answered, so the Inbox may not be the kept one")
      load.cancel()
      runs.append(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
    }
    print("cold start: kept inbox shown in \(runs.map { String(format: "%.1f", $0) }) ms, the server not answering")
  }
}
}
