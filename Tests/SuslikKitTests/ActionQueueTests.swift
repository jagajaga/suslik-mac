import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: offline.cache
/// Changes made offline: shown done at once with a pending mark, kept on disk, sent once the server answers with an
/// Idempotency-Key that stays the same on every retry, never twice, and put back with a message only when refused.
extension OfflineNetworkTests {
  @MainActor @Suite struct ActionQueueTests {
    static let session = Session(server: "https://gw.example.test/app", token: "t0k", ownerName: "A", botName: "B")

    nonisolated static func file() -> URL {
      FileManager.default.temporaryDirectory.appendingPathComponent("actions-\(UUID().uuidString).json")
    }

    /// A gateway with one chat that takes every change (or answers [status] to them).
    nonisolated static func server(status: Int = 200) -> NetStub.Mode {
      .serve { r in
        let path = r.url!.path
        if r.httpMethod == "GET", path.hasSuffix("/api/v1/chats") {
          return (200, Data(#"{"chats":[{"id":1,"title":"Trip","updatedAt":5}]}"#.utf8), [:])
        }
        if status != 200 { return (status, Data(#"{"error":"Not allowed"}"#.utf8), [:]) }
        if r.httpMethod == "PATCH", path.hasSuffix("/api/v1/chats/1") {
          let body = (try? JSONSerialization.jsonObject(with: r.httpBody ?? Data()) as? [String: Any]) ?? [:]
          var chat: [String: Any] = ["id": 1, "title": "Trip", "updatedAt": 5]
          for (k, v) in body { chat[k] = v }
          return (200, try! JSONSerialization.data(withJSONObject: chat), [:])
        }
        return (200, Data("{}".utf8), [:])
      }
    }

    func store(_ url: URL) async -> Store {
      NetStub.reset(Self.server())
      // Time limits of a real server, not the stub's 1 s: nothing here waits for one to run out (offline fails at once),
      // and on a busy Mac the first list took longer than 1 s, so there was no chat to change and no change went out
      // (run 48755210005: no keys at all).
      let client = NetStub.client(timeouts: .standard)
      let s = Store(session: Self.session, backend: client, outbox: Outbox(url: nil))
      s.actions = ActionQueue(url: url)
      await s.refresh()
      #expect(s.chat(1) != nil, "the server's list, with the chat the changes are made to")
      return s
    }

    func changes() -> [URLRequest] { NetStub.requests.filter { $0.httpMethod != "GET" } }

    @Test func offlineAChangeShowsDoneWaitsOnDiskAndGoesOutWithItsKey() async throws {
      let url = Self.file()
      let s = await store(url)
      NetStub.set(.offline)
      await s.setMuted(1, true)
      #expect(s.chat(1)?.muted == true, "shown done at once")
      #expect(s.lastError == nil, "waiting is no error")
      #expect(s.actions.pendingChats == [1], "the pending mark")
      let waiting = try #require(s.actions.pending.first)
      #expect(UUID(uuidString: waiting.id) != nil, "a UUID key")
      #expect(ActionQueue(url: url).pending == s.actions.pending, "kept on disk")

      // Back online: sent with its key, once, and the mark goes.
      NetStub.set(Self.server())
      let tried = changes().count
      await s.flushActions()
      let sent = changes().dropFirst(tried)
      #expect(sent.count == 1)
      #expect(sent.first?.value(forHTTPHeaderField: "Idempotency-Key") == waiting.id)
      #expect(s.actions.isEmpty)
      #expect(s.chat(1)?.muted == true)
      await s.flushActions()
      #expect(changes().count == tried + 1, "nothing sent twice")
    }

    @Test func everyRetryCarriesTheSameKey() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      await s.setArchived(1, true)
      await s.flushActions()
      await s.flushActions()
      NetStub.set(Self.server())
      await s.flushActions()
      let keys = changes().compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }
      #expect(keys.count == 4, "the first try, two with no answer, the one that went through")
      #expect(Set(keys).count == 1, "one key for every try of one change: \(keys)")
    }

    @Test func aNewerChangeOfTheSameThingReplacesTheWaitingOne() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      await s.setMuted(1, true)
      await s.setMuted(1, false)
      await s.rename(1, to: "Golvik")
      #expect(s.actions.pending.count == 2, "mute and unmute are one change; the name another")
      NetStub.set(Self.server())
      let tried = changes().count
      await s.flushActions()
      let bodies = changes().dropFirst(tried).compactMap { StubBody.json($0) }
      #expect(bodies.contains { $0["muted"] as? Bool == false })
      #expect(!bodies.contains { $0["muted"] as? Bool == true }, "the earlier change is never sent")
      #expect(s.chat(1)?.title == "Golvik")
    }

    @Test func theServersListWhileWaitingKeepsTheChangeShown() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      await s.setArchived(1, true)
      #expect(s.archived.map(\.id) == [1])
      // The list comes back from a server that has not had the change yet (only reads answer).
      NetStub.set(.serve { r in
        r.httpMethod == "GET" ? (200, Data(#"{"chats":[{"id":1,"title":"Trip","updatedAt":5}]}"#.utf8), [:]) : (503, Data(), [:])
      })
      await s.refresh()
      #expect(s.archived.map(\.id) == [1], "still archived while the change waits")
      #expect(!s.actions.isEmpty, "503: still waiting")
    }

    @Test func aRefusalPutsItBackWithAMessage() async throws {
      let s = await store(Self.file())
      NetStub.set(Self.server(status: 403))
      await s.setMuted(1, true)
      #expect(s.chat(1)?.muted == false, "put back")
      #expect(s.lastError == "Not allowed")
      #expect(s.actions.isEmpty)
    }

    @Test func aWaitingChangeRefusedLaterIsPutBackToo() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      await s.setMuted(1, true)
      NetStub.set(Self.server(status: 403))
      await s.flushActions()
      #expect(s.actions.isEmpty)
      #expect(s.lastError == "Not allowed")
      #expect(s.chat(1)?.muted == false, "the server's state again")
    }

    @Test func stillRunningOnTheServerIsTriedAgainNotRefused() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      await s.setMuted(1, true)
      NetStub.set(.serve { r in r.httpMethod == "GET" ? (200, Data(#"{"chats":[]}"#.utf8), [:]) : (409, Data(#"{"error":"idempotency_in_progress"}"#.utf8), ["Retry-After": "1"]) })
      await s.flushActions()
      #expect(s.actions.pending.count == 1)
      #expect(s.lastError == nil)
    }

    @Test func markReadOfflineWaitsAndTheChatIsReadNow() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      await s.markRead(chatId: 1, upTo: 9)
      #expect(s.chat(1)?.unreadCount == 0)
      #expect(s.actions.pending.map(\.target) == ["read:1"])
    }

    @Test func inboxReadAndDismissWaitAndADismissDropsTheRead() async throws {
      let s = await store(Self.file())
      NetStub.set(.offline)
      #expect(await s.perform(.inboxRead(id: "n1")))
      #expect(s.actions.pendingInbox == ["n1"])
      #expect(await s.perform(.inboxDismiss(id: "n1")))
      #expect(s.actions.pending.map(\.target) == ["inbox-dismiss:n1"])
      NetStub.set(Self.server())
      await s.flushActions()
      #expect(s.actions.isEmpty)
      #expect(changes().last?.url?.path.hasSuffix("/api/v1/inbox/n1/dismiss") == true)
    }

    @Test func aChangeIsNeverSentWithoutItsKeyAndReadsNeverCarryOne() async throws {
      let s = await store(Self.file())
      await s.setMuted(1, true)
      #expect(changes().last?.value(forHTTPHeaderField: "Idempotency-Key") != nil)
      #expect(NetStub.requests.filter { $0.httpMethod == "GET" }.allSatisfy { $0.value(forHTTPHeaderField: "Idempotency-Key") == nil })
    }
  }
}

enum StubBody {
  static func json(_ r: URLRequest) -> [String: Any]? {
    guard let b = r.httpBody else { return nil }
    return try? JSONSerialization.jsonObject(with: b) as? [String: Any]
  }
}
