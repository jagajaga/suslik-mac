import Foundation
import Synchronization
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The demo's places behind a real GatewayClient (URLSession and the iPhone's ResponseCache), or no server at all.
nonisolated final class PhoneDemoServer: URLProtocol, @unchecked Sendable {
  private static let away = Mutex(false)
  static let demo = DemoBackend(wordDelay: 0)
  static func offline(_ on: Bool) { away.withLock { $0 = on } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    if Self.away.withLock({ $0 }) {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    let r = request
    Task {
      let c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!
      let path = String(c.path.dropFirst())
      var code = 200
      var data = Data()
      do { data = try await Self.demo.sectionsData(r.httpMethod ?? "GET", path, query: c.queryItems ?? [], body: nil) } catch {
        code = 500
        data = Data(#"{"error":"demo"}"#.utf8)
      }
      let resp = HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}

/// Offline first on the iPhone (feature: offline.cache, cache.offline): its gateway keeps each answer in the account's
/// folder, its Store keeps the chats there, and every place opens from that copy at once, with the server gone too.
@MainActor @Suite(.serialized) struct OfflinePhoneTests {
  static let session = Session(server: "https://demo.test", token: "phone-t0k", ownerName: "Alex", botName: "Суслик")

  static func root() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("offline-phone-\(UUID().uuidString)", isDirectory: true) }

  /// A launch's gateway on the demo server, keeping its answers under [root] as the app keeps them in Application Support.
  static func gateway(_ root: URL) -> GatewayClient {
    GatewayClient(server: session.server, token: session.token, protocols: [PhoneDemoServer.self],
                  cache: ResponseCache(dir: AccountFiles(root: root, session: session).responses))
  }

  // feature: offline.cache
  /// The iPhone's gateway keeps its answers in the account's own folder, as the Mac's does (gone at sign-out).
  @Test func theGatewayKeepsItsAnswersInTheAccountsFolder() {
    let s = Session(server: "https://keeps.example", token: "keeps-token", ownerName: "A", botName: "B")
    defer { AccountFiles(root: PhoneModel.support, session: s).remove() }
    let gw = PhoneModel.gateway(s)
    #expect(gw.keepsAnswers)
    #expect(gw.cache?.dir == AccountFiles(root: PhoneModel.support, session: s).responses)
  }

  // feature: offline.cache
  /// The chats as this iPhone kept them draw on the next launch before anything is asked, an opened chat's messages
  /// too; with the server away they stay, and the indicator says "Offline · updated …".
  @Test func theChatsDrawFromWhatThisIPhoneKept() async throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let first = Store(session: Self.session, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    PhoneModel.keep(first, root: root, persist: true)
    await first.refresh()
    await first.open(101, markRead: false)
    first.keepNow()
    #expect(!first.chats.isEmpty)

    let away = DemoBackend(wordDelay: 0)
    await away.setChatsUnreachable(true)
    let next = Store(session: Self.session, backend: away, outbox: Outbox(url: nil))
    PhoneModel.keep(next, root: root, persist: true)
    // At once: nothing asked yet.
    #expect(next.chats.map(\.id) == first.chats.map(\.id))
    #expect(next.chatsFreshness.hasData)
    await next.open(101, markRead: false)
    #expect(!(next.messages[101] ?? []).isEmpty, "the opened chat's messages as kept")
    await next.refresh()
    #expect(next.chats.map(\.id) == first.chats.map(\.id), "the server away: the kept list stays")
    #expect(next.chatsFreshness.state == .offline)
    guard case .offline? = Freshness.indicator(of: [next.chatsFreshness]) else {
      Issue.record("the indicator says Offline · updated …")
      return
    }
  }

  // feature: offline.cache
  /// Nothing is kept for the demo (persist false) and nothing outlives a sign-out: the account's folder goes.
  @Test func theDemoKeepsNothingAndSigningOutForgets() async throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root) }
    let demo = Store(session: PhoneModel.demoSession, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    PhoneModel.keep(demo, root: root, persist: false)
    await demo.refresh()
    demo.keepNow()
    #expect(!FileManager.default.fileExists(atPath: AccountFiles(root: root, session: PhoneModel.demoSession).store.path))

    let kept = Store(session: Self.session, backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    PhoneModel.keep(kept, root: root, persist: true)
    await kept.refresh()
    kept.keepNow()
    let files = AccountFiles(root: root, session: Self.session)
    #expect(FileManager.default.fileExists(atPath: files.store.path))
    files.remove()
    #expect(!FileManager.default.fileExists(atPath: files.dir.path))
  }

  // feature: cache.offline
  /// People and Meetings open from the copy on this iPhone: the second launch, with the server gone, shows the same
  /// meetings and people at once, and the indicator says "Offline · updated …".
  @Test func peopleAndMeetingsOpenFromTheCopyOnThisIPhone() async throws {
    let root = Self.root()
    defer { try? FileManager.default.removeItem(at: root); PhoneDemoServer.offline(false) }
    PhoneDemoServer.offline(false)
    let online = Self.gateway(root)
    var meetings: [Recording] = [], people: [PersonEntry] = []
    let m1 = Freshness(), p1 = Freshness()
    await MeetingsScreen.load(m1, backend: online) { meetings = $0 }
    await PeopleScreen.load(p1, backend: online) { named, _ in people = named }
    #expect(!meetings.isEmpty)
    #expect(!people.isEmpty)
    #expect(m1.state == .fresh && p1.state == .fresh)

    PhoneDemoServer.offline(true)
    let away = Self.gateway(root)
    var keptMeetings: [Recording] = [], keptPeople: [PersonEntry] = []
    let m2 = Freshness(), p2 = Freshness()
    await MeetingsScreen.load(m2, backend: away) { keptMeetings = $0 }
    await PeopleScreen.load(p2, backend: away) { named, _ in keptPeople = named }
    #expect(keptMeetings.map(\.id) == meetings.map(\.id))
    #expect(keptPeople.map(\.id) == people.map(\.id))
    #expect(m2.problem == nil && p2.problem == nil, "never a blank page with a copy on the iPhone")
    #expect(m2.state == .offline && p2.state == .offline)
    guard case .offline? = Freshness.indicator(of: [m2, p2]) else {
      Issue.record("the indicator says Offline · updated …")
      return
    }
  }
}
