import Foundation
import Testing
@testable import SuslikKit

// feature: offline.cache
/// The chat list's indicator tells the truth: never "Offline" while the server answers, and a list that could not
/// update is asked for again once the server answers, not only at the live stream's next hello or on Retry.
/// (2026-12-07: "Offline · updated 54 min ago" stayed for half an hour on a Mac whose every other request succeeded:
/// the list's request after a wake failed on a connection that had died in its sleep, and nothing asked again.)
@MainActor @Suite struct OfflineReviveTests {
  static let session = Session(server: "demo", token: "demo", ownerName: "A", botName: "B")

  @Test func aListThatFailsWhileTheLiveStreamIsUpIsAskedForAgainAndTheIndicatorGoes() async throws {
    let backend = DemoBackend(wordDelay: 0)
    let s = Store(session: Self.session, backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    #expect(s.chatsFreshness.state == .fresh)
    // The wake: the list's request fails (its connection died meanwhile); the live stream comes back at once.
    await backend.setChatsUnreachable(true)
    s.start()
    defer { s.stop() }
    try await untilOrStop("live") { s.live }
    // The hello's own catch-up refreshes too, and may finish after this one (it supersedes it): its settled word counts.
    await s.refresh()
    try await untilOrStop("the list's failure said") { s.chatsFreshness.state == .failed }
    if case .offline? = s.chatsFreshness.indicator { Issue.record("said Offline while the live stream was up") }
    // The connection is fine again: the list comes without Retry and without another hello.
    await backend.setChatsUnreachable(false)
    // By itself, at the backoff's next try (ChatsRevive: up to 60 s after a failed one; a busy Mac fails more first).
    try await untilOrStop("the list asked for again", timeout: .seconds(120)) { s.chatsFreshness.state == .fresh }
    #expect(s.chatsFreshness.indicator == nil)
  }

  @Test func offlineWhileAsleepGoesOnceTheServerAnswersAgain() async throws {
    let backend = DemoBackend(wordDelay: 0)
    let s = Store(session: Self.session, backend: backend, outbox: Outbox(url: nil))
    await s.refresh()
    // Asleep: the live stream dropped and did not come back (nothing answers): offline, rightly.
    let dropped = Date().addingTimeInterval(-54 * 60)
    s.chatsFreshness.unreachable(since: dropped)
    #expect(s.chatsFreshness.indicator == .offline(since: dropped))
    // Awake, the list's first request lost; then everything answers.
    await backend.setChatsUnreachable(true)
    s.start()
    defer { s.stop() }
    try await untilOrStop("live") { s.live }
    await backend.setChatsUnreachable(false)
    // By itself, at the backoff's next try (ChatsRevive: up to 60 s after a failed one; a busy Mac fails more first).
    try await untilOrStop("no longer offline", timeout: .seconds(120)) { s.chatsFreshness.state == .fresh }
    #expect(s.chatsFreshness.indicator == nil)
    #expect(s.chatsFreshness.savedAt.map { Date().timeIntervalSince($0) < 60 } == true, "the age is the new list's")
  }

  @Test func aStreamThatDropsWhileRequestsSucceedIsNotOffline() {
    let f = Freshness()
    f.showKept(at: Date().addingTimeInterval(-600))
    var answers = true
    f.serverAnswers = { answers }
    f.unreachable(since: Date())
    #expect(f.state != .offline)
    answers = false
    f.unreachable(since: Date())
    #expect(f.state == .offline, "nothing answers: offline")
  }

  @Test func aStoppedRefreshIsNotOffline() async {
    let f = Freshness()
    await f.refresh { }
    await f.refresh { throw URLError(.cancelled) }
    #expect(f.state == .fresh)
    await f.refresh { throw GatewayError(status: 0, message: "cancelled", urlCode: .cancelled) }
    #expect(f.state == .fresh)
    await f.refresh { throw GatewayError(status: 0, message: "lost", urlCode: .networkConnectionLost) }
    #expect(f.state == .offline)
  }

  @Test func theListIsAskedForAgainAtOnceThenLessOften() {
    var r = ChatsRevive()
    let t0 = Date()
    let idle = r.due(stuck: true, serverAnswers: false, now: t0)
    #expect(!idle, "nothing answers: not asked")
    let first = r.due(stuck: true, serverAnswers: true, now: t0)
    #expect(first, "at once")
    r.tried(fresh: false, now: t0)
    let early = r.due(stuck: true, serverAnswers: true, now: t0.addingTimeInterval(4))
    #expect(!early)
    let later = r.due(stuck: true, serverAnswers: true, now: t0.addingTimeInterval(5))
    #expect(later)
    #expect((1...6).map { ChatsRevive.wait(after: $0) } == [5, 10, 20, 40, 60, 60])
    let fresh = r.due(stuck: false, serverAnswers: true, now: t0)
    #expect(!fresh, "fresh again")
    #expect(r.attempts == 0)
  }
}

extension OfflineNetworkTests {
  /// The gateway client knows the server answers (any request, the live stream's pong), and the list's indicator
  /// believes it over one lost request.
  @MainActor @Suite struct ServerAnswersTests {
    static let session = Session(server: "https://gw.example.test/app", token: "t0k", ownerName: "A", botName: "B")

    nonisolated static func serve(_ r: URLRequest) -> (Int, Data, [String: String]) {
      if r.url!.path.hasSuffix("/api/v1/chats") { return (200, Data(#"{"chats":[{"id":1,"title":"Trip","updatedAt":5}]}"#.utf8), [:]) }
      return (200, Data("{}".utf8), [:])
    }

    @Test func aLostListRequestWhileOthersAnswerSaysCouldNotUpdateNotOffline() async throws {
      NetStub.reset(.serve(Self.serve))
      let client = NetStub.client()
      let s = Store(session: Self.session, backend: client, outbox: Outbox(url: nil))
      #expect(!client.answeredLately)
      await s.refresh()
      #expect(s.chatsFreshness.state == .fresh)
      #expect(client.answeredLately)
      NetStub.set(.lose({ $0.url!.path.hasSuffix("/api/v1/chats") }, serve: Self.serve))
      await s.refresh()
      #expect(s.chatsFreshness.state == .failed)
      #expect(s.chatsFreshness.indicator == .failed)
    }

    @Test func nothingAnsweringIsOffline() async throws {
      NetStub.reset(.serve(Self.serve))
      let s = Store(session: Self.session, backend: NetStub.client(), outbox: Outbox(url: nil))
      s.chatsFreshness.showKept(at: Date().addingTimeInterval(-60))
      NetStub.set(.offline)
      await s.refresh()
      #expect(s.chatsFreshness.state == .offline)
    }
  }
}
