import Foundation
import Testing
@testable import SuslikKit

// feature: offline.cache
/// The gateway's answers kept per account (ResponseCache), asked for again with If-None-Match, read before the network
/// and in its place when it is away; every request's time limit; the one freshness model's states and words.
extension OfflineNetworkTests {
@MainActor @Suite struct OfflineCacheTests {
  nonisolated static func tempDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("offline-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
  }

  nonisolated static func inbox(_ titles: [String]) -> Data {
    let items = titles.enumerated().map { i, t in #"{"id":"n\#(i)","title":"\#(t)","body":"","createdAt":1700000000}"# }
    return Data(#"{"items":[\#(items.joined(separator: ","))]}"#.utf8)
  }

  /// A server whose inbox is [titles] with ETag [etag] (nil: a server without ETags); a matching If-None-Match gets 304.
  nonisolated static func server(_ titles: [String], etag: String?) -> NetStub.Mode {
    .serve { r in
      if let etag, r.value(forHTTPHeaderField: "If-None-Match") == etag { return (304, Data(), ["ETag": etag]) }
      return (200, inbox(titles), etag.map { ["ETag": $0, "Content-Type": "application/json"] } ?? ["Content-Type": "application/json"])
    }
  }

  // MARK: ETag and 304

  @Test func anAnswerIsKeptWithItsETagAndAskedForAgainWithIfNoneMatch() async throws {
    NetStub.reset(Self.server(["Brief"], etag: #"W/"abc""#))
    let cache = ResponseCache(dir: Self.tempDir())
    let gw = NetStub.client(cache: cache)
    #expect(try await gw.inbox().map(\.title) == ["Brief"])
    #expect(NetStub.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
    let kept = try #require(cache.answer("api/v1/inbox?limit=200"))
    #expect(kept.etag == #"W/"abc""#)

    // The second time: If-None-Match, a 304 with no body, the kept body, and "saved at" moves on.
    try await Task.sleep(for: .milliseconds(20))
    #expect(try await gw.inbox().map(\.title) == ["Brief"])
    let second = try #require(NetStub.requests.last)
    #expect(second.value(forHTTPHeaderField: "If-None-Match") == #"W/"abc""#)
    #expect(second.cachePolicy == .reloadIgnoringLocalCacheData)
    let after = try #require(cache.answer("api/v1/inbox?limit=200"))
    #expect(after.body == kept.body)
    #expect(after.savedAt > kept.savedAt)
  }

  @Test func aServerWithoutETagsJustSendsWholeAnswers() async throws {
    NetStub.reset(Self.server(["One"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    let gw = NetStub.client(cache: cache)
    _ = try await gw.inbox()
    NetStub.set(Self.server(["One", "Two"], etag: nil))
    #expect(try await gw.inbox().map(\.title) == ["One", "Two"])
    #expect(NetStub.requests.allSatisfy { $0.value(forHTTPHeaderField: "If-None-Match") == nil })
    #expect(cache.answer("api/v1/inbox?limit=200")?.etag == nil)
  }

  @Test func aChangedAnswerReplacesTheKeptOne() async throws {
    NetStub.reset(Self.server(["Old"], etag: #"W/"1""#))
    let cache = ResponseCache(dir: Self.tempDir())
    let gw = NetStub.client(cache: cache)
    _ = try await gw.inbox()
    NetStub.set(Self.server(["New"], etag: #"W/"2""#))
    #expect(try await gw.inbox().map(\.title) == ["New"])
    #expect(cache.answer("api/v1/inbox?limit=200")?.etag == #"W/"2""#)
  }

  @Test func urlSessionKeepsNothingOfItsOwnBesideTheCache() {
    // Its cache answered offline with an old copy as if fresh: only ResponseCache keeps answers.
    let gw = NetStub.client(cache: ResponseCache(dir: Self.tempDir()))
    #expect(gw.session.configuration.urlCache == nil)
    #expect(gw.session.configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
  }

  // MARK: what is never kept

  @Test func secretsSignInAndFilesAreNeverKept() async throws {
    for p in ["api/v1/secrets", "api/v1/secrets/payments", "api/v1/secure/vault", "api/v1/connect/google/login", "api/v1/auth/me",
              "api/v1/files/f1", "api/v1/meetings/v1/recordings/r1/audio", "api/v1/notes/workspace/file", "api/v1/devices",
              "api/v1/tokens", "app/mac/appcast.xml"] {
      #expect(!ResponseCache.mayKeep(path: p), "\(p) must not be kept")
    }
    for p in ["api/v1/chats", "api/v1/inbox", "api/v1/meetings/v1/recordings", "api/v1/people/p1/dossier", "api/v1/notes",
              "api/v1/files", "api/v1/connect", "api/v1/graphs/pulse", "api/v1/favourites"] {
      #expect(ResponseCache.mayKeep(path: p), "\(p) should be kept")
    }
    // A running sign-in and an extension's page (polled every 1.5 s while one waits): its address, code and link.
    for p in ["api/v1/connect/ext/x", "api/v1/connect/ext/x/signin", "api/v1/Connect/Ext/x/signin", "/api/v1/connect/ext/x?view=full"] {
      #expect(!ResponseCache.mayKeep(path: p), "\(p) must not be kept")
    }
    NetStub.reset(.serve { _ in (200, Data(#"{"sections":[]}"#.utf8), ["ETag": #"W/"s""#]) })
    let cache = ResponseCache(dir: Self.tempDir())
    _ = try? await NetStub.client(cache: cache).secretsOverview()
    #expect(try FileManager.default.contentsOfDirectory(atPath: cache.dir!.path).isEmpty)
  }

  /// A copy an older build kept of a route now refused is dropped the first time the route is asked for again.
  @Test func aRefusedRouteDropsTheCopyAnOlderBuildKept() async throws {
    let cache = ResponseCache(dir: Self.tempDir())
    cache.put("api/v1/connect/ext/x/signin", body: Data(#"{"login":{"code":"OLD-SIGNIN-MARKER"}}"#.utf8), etag: nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: cache.dir!.path).count == 1)
    NetStub.reset(.serve { _ in (200, Data(#"{"login":{"code":"NEW-SIGNIN-MARKER"}}"#.utf8), ["Content-Type": "application/json"]) })
    _ = try await NetStub.client(cache: cache).sectionsData("GET", "api/v1/connect/ext/x/signin", query: [], body: nil)
    #expect(cache.answer("api/v1/connect/ext/x/signin") == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: cache.dir!.path).isEmpty)
  }

  /// `Cache-Control: no-store` (the server's secret-bearing routes): the answer is used but never kept, and a copy kept
  /// before for the same request is dropped. `no-cache` still keeps it (ask again before using it).
  @Test func aNoStoreAnswerIsNotKeptAndDropsTheOldCopy() async throws {
    NetStub.reset(.serve { _ in (200, Self.inbox(["Kept"]), ["ETag": #"W/"k""#, "Cache-Control": "private, no-cache", "Content-Type": "application/json"]) })
    let dir = Self.tempDir()
    let cache = ResponseCache(dir: dir)
    let gw = NetStub.client(cache: cache)
    _ = try await gw.inbox()
    #expect(cache.answer("api/v1/inbox?limit=200") != nil, "no-cache is kept")
    NetStub.set(.serve { _ in (200, Self.inbox(["NO-STORE-MARKER"]), ["Cache-Control": "private, No-Store", "Content-Type": "application/json"]) })
    #expect(try await gw.inbox().map(\.title) == ["NO-STORE-MARKER"], "the answer itself is used")
    #expect(cache.answer("api/v1/inbox?limit=200") == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    #expect(ResponseCache(dir: dir).answer("api/v1/inbox?limit=200") == nil, "nothing for the next launch either")
    // Nothing kept to fall back on: a cache-only read finds nothing.
    #expect(await CacheRead.only { try await gw.inbox() } == nil)
  }

  /// The connect overview is kept (Connections opens from it), but never the sign-ins it carries: no QR code, no
  /// Telegram login link, no address to open, no state or code, in any file either cache writes.
  @Test func noSignInReachesAnyKeptFile() async throws {
    let qrRow = "101100111000111101011"
    let rows = (0..<21).map { _ in "\"\(qrRow)\"" }.joined(separator: ",")
    let body = Data("""
    {"connections":[
      {"id":"telegram","kind":"signin","state":"switching","title":"Telegram",
       "login":{"id":"l1","state":"waiting","message":"Scan the code","link":"tg://login?token=LinkMarker0042abc",
                "qr":{"size":21,"rows":[\(rows)]},"url":"https://signin.example.com/UrlMarker0042","hint":"HintMarker0042"}},
      {"id":"google","kind":"signin","state":"connected","title":"Google","accounts":[{"label":"work","email":"ann@example.com"}]}],
     "extensions":[{"id":"ext1","signin":{"kind":"open_url","login":{"url":"https://signin.example.com/a?state=StateMarker0042",
                    "code":"CodeMarker0042","link":"https://link.example.com/DeviceLinkMarker0042"}}}],
     "more":{"connectors":[],"custom":[{"id":"c1","name":"Notes tools","url":"https://mcp.example.com/PathMarker0042",
             "host":"mcp.example.com","header":"Authorization","state":"connected","tools":3}]}}
    """.utf8)
    NetStub.reset(.serve { _ in (200, body, ["ETag": #"W/"c""#, "Cache-Control": "private, no-cache", "Content-Type": "application/json"]) })
    let responses = Self.tempDir(), connect = Self.tempDir()
    let gw = NetStub.client(cache: ResponseCache(dir: responses))
    let model = ConnectionsModel(backend: gw, fast: 60, slow: 60, cache: ConnectCache(server: "https://gw.example.test/app", dir: connect))
    await model.load()
    #expect(model.list?["telegram"]?.login?.link != nil, "the live answer keeps its sign-in")

    #expect(model.list?.more?.custom.first?.url == "https://mcp.example.com/PathMarker0042", "the live answer keeps its address")
    let markers = ["PathMarker0042", "LinkMarker0042", "UrlMarker0042", "HintMarker0042", "StateMarker0042", "CodeMarker0042", "DeviceLinkMarker0042", qrRow]
    var files = 0
    for dir in [responses, connect] {
      for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
        files += 1
        let text = String(decoding: try Data(contentsOf: f), as: UTF8.self)
        for m in markers { #expect(!text.contains(m), "\(f.lastPathComponent) keeps \(m)") }
      }
    }
    #expect(files == 2, "both caches still keep the overview")
    // What is kept still draws the page, without the sign-in; and its validator is gone, so a 304 never hands the
    // stripped copy back as the server's answer.
    let kept = ConnectionsModel(backend: gw, cache: ConnectCache(server: "https://gw.example.test/app", dir: connect))
    #expect(kept.source == .cached && kept.list?["telegram"]?.state == .switching && kept.list?["telegram"]?.login == nil)
    #expect(kept.list?["google"]?.accounts.map(\.email) == ["ann@example.com"])
    let mine = try #require(kept.list?.more?.custom.first)
    #expect(mine.host == "mcp.example.com" && mine.url == "https://mcp.example.com/" && mine.tools == 3, "drawn from its host")
    let answer = try #require(gw.cache?.answer("api/v1/connect"))
    #expect(answer.etag == nil)
    _ = try await gw.connectionsData()
    #expect(NetStub.requests.last?.value(forHTTPHeaderField: "If-None-Match") == nil)
  }

  // MARK: reading what is kept

  @Test func aCacheOnlyReadNeverTouchesTheNetwork() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let dir = Self.tempDir()
    _ = try await NetStub.client(cache: ResponseCache(dir: dir)).inbox()
    NetStub.reset(.hang)
    // Another launch: a new client on the same folder.
    let gw = NetStub.client(cache: ResponseCache(dir: dir))
    let kept = try #require(await CacheRead.only { try await gw.inbox() })
    #expect(kept.value.map(\.title) == ["Kept"])
    #expect(NetStub.requests.isEmpty)
    // Nothing kept for another page: nil, still no request.
    #expect(await CacheRead.only { try await gw.recordings() } == nil)
    #expect(NetStub.requests.isEmpty)
  }

  @Test func offlineAReadFallsBackToTheKeptAnswerOnlyWhenAskedTo() async throws {
    NetStub.reset(Self.server(["Kept"], etag: #"W/"k""#))
    let cache = ResponseCache(dir: Self.tempDir())
    let gw = NetStub.client(cache: cache)
    _ = try await gw.inbox()
    NetStub.set(.offline)
    // A plain read fails as before.
    await #expect(throws: GatewayError.self) { try await gw.inbox() }
    // A fall-back read answers from the kept copy and says why.
    let log = CacheRead.Log()
    let items = try await CacheRead.$mode.withValue(.fallBack) { try await CacheRead.$log.withValue(log) { try await gw.inbox() } }
    #expect(items.map(\.title) == ["Kept"])
    #expect(log.failure?.isNetwork == true)
    #expect(log.keptSince == cache.answer("api/v1/inbox?limit=200")?.savedAt)
  }

  @Test func onceTheServerIsFoundAwayTheOtherReadsOfTheLoadDoNotWaitAgain() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    let fixed = Date(timeIntervalSince1970: 1_800_000_000)
    let gw = NetStub.client(cache: cache, timeouts: .init(read: 0.3, connect: 0.3, mutation: 1, transfer: 2), now: { fixed })
    _ = try await gw.inbox()
    _ = try? await gw.inbox(limit: 5)
    // Both a normal load and a Retry (where `awayNow` is bypassed) share one time limit across every read in the load.
    for asked in [false, true] {
      NetStub.reset(.hang)
      let log = CacheRead.Log()
      let both = try await CacheRead.$asked.withValue(asked) {
        try await CacheRead.$mode.withValue(.fallBack) {
          try await CacheRead.$log.withValue(log) { (try await gw.inbox(), try await gw.inbox(limit: 5)) }
        }
      }
      #expect(both.0.map(\.title) == ["Kept"] && both.1.map(\.title) == ["Kept"])
      // Counted, not timed: the only wait a read has is its request's time limit, so one request is one time limit for the
      // load (a clock bound failed on a busy Mac, its timers late by seconds).
      #expect(NetStub.requests.count == 1, "the second read asked (asked=\(asked)), and so waited out a time limit of its own")
      #expect(log.failure?.isNetwork == true)
    }
  }

  /// One request found the server away (a dead network: no answer within the time limit): the loads after it, of other
  /// pages, show what is kept at once as offline, until the server answers again; a read with nothing kept and a
  /// Retry still ask it. A request stopped on purpose finds nothing.
  @Test func afterOneRequestFoundTheServerAwayTheNextLoadsDoNotWaitAgain() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    let fixed = Date(timeIntervalSince1970: 1_800_000_000)
    let gw = NetStub.client(cache: cache, timeouts: .init(read: 30, connect: 30, mutation: 30, transfer: 30), now: { fixed })
    _ = try await gw.inbox()
    _ = try await gw.inbox(limit: 5)
    NetStub.set(.hang)
    func fallBack<T>(_ read: () async throws -> T) async throws -> (T, CacheRead.Log) {
      let log = CacheRead.Log()
      let v = try await CacheRead.$mode.withValue(.fallBack) { try await CacheRead.$log.withValue(log) { try await read() } }
      return (v, log)
    }
    // A request stopped on purpose (a page closed) says nothing of the server: long timeout so a busy Mac cancels it
    // before it can time out.
    let beforeStop = NetStub.requests.count
    let stopped = Task { try await gw.inbox(limit: 9) }
    while NetStub.requests.count == beforeStop { try await Task.sleep(for: .milliseconds(10)) }
    stopped.cancel()
    _ = try? await stopped.value
    #expect(gw.awayNow == nil, "a cancelled request did not find the server away")
    // The first load asks, waits out its time limit, and shows the kept answer.
    gw.timeouts = .init(read: 0.3, connect: 0.3, mutation: 1, transfer: 2)
    let beforeFirst = NetStub.requests.count
    let (first, firstLog) = try await fallBack { try await gw.inbox() }
    #expect(first.map(\.title) == ["Kept"] && firstLog.failure?.isNetwork == true && NetStub.requests.count == beforeFirst + 1)
    #expect(gw.awayNow?.isNetwork == true)
    // The next load, of another page, does not ask: the kept answer at once, as offline. Counted, not timed: the only
    // wait a read has is its request's time limit, so no request is no wait (a clock bound failed on a busy Mac).
    let asked = NetStub.requests.count
    let (next, log) = try await fallBack { try await gw.inbox(limit: 5) }
    #expect(next.map(\.title) == ["Kept"])
    #expect(log.failure?.isNetwork == true, "said as offline")
    #expect(NetStub.requests.count == asked, "it asked, and so waited out a time limit of its own")
    // Nothing kept for it: it still asks (and fails after its limit).
    await #expect(throws: GatewayError.self) { _ = try await fallBack { try await gw.inbox(limit: 7) } }
    #expect(NetStub.requests.count == asked + 1)
    // Retry asks the server even so; back, it answers and the server is no longer away.
    NetStub.set(Self.server(["Fresh"], etag: nil))
    let (again, againLog) = try await CacheRead.$asked.withValue(true) { try await fallBack { try await gw.inbox(limit: 5) } }
    #expect(again.map(\.title) == ["Fresh"] && againLog.failure == nil)
    #expect(gw.awayNow == nil)
    let (after, _) = try await fallBack { try await gw.inbox() }
    #expect(after.map(\.title) == ["Fresh"], "asked again once the server answered")
  }

  /// The indicator's Retry and the problem's Try Again ask the server, even one found away a moment ago.
  @Test func retryAsksTheServerEvenWhenItWasFoundAway() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    let fixed = Date(timeIntervalSince1970: 1_800_000_000)
    let gw = NetStub.client(cache: cache, now: { fixed })
    _ = try await gw.inbox()
    NetStub.set(.offline)
    let f = Freshness()
    var shown: [String] = []
    await f.load({ try await gw.inbox() }) { shown = $0.map(\.title) }
    #expect(f.state == .offline && gw.awayNow != nil)
    let asked = NetStub.requests.count
    await f.load({ try await gw.inbox() }) { shown = $0.map(\.title) }
    #expect(NetStub.requests.count == asked, "a load right after: what is kept, not asked")
    NetStub.set(Self.server(["Fresh"], etag: nil))
    await f.retry()
    #expect(NetStub.requests.count == asked + 1, "Retry asked")
    #expect(shown == ["Fresh"] && f.state == .fresh)
  }

  /// A page that does not keep its data (Settings) says no network and no answer in the contract's words.
  @Test func withoutKeptDataTheProblemIsInTheContractsWords() {
    #expect(Freshness.problem(GatewayError(status: 0, message: "Could not connect to the server.")) == .offline)
    #expect(Freshness.problem(GatewayError.timedOut(after: 15)) == .timedOut(GatewayError.timedOut(after: 15).message))
    #expect(Freshness.problem(GatewayError(status: 403, message: "Only the owner")) == .server("Only the owner"))
    #expect(Freshness.text(Freshness.problem(URLError(.notConnectedToInternet))) == "You're offline. This page hasn't been saved on this device yet.")
  }

  @Test func theOldestAnswersGoWhenTheCacheIsFull() throws {
    let cache = ResponseCache(dir: Self.tempDir(), maxBytes: 4000)
    for i in 0..<10 {
      cache.put("api/v1/k\(i)", body: Data(repeating: UInt8(i), count: 900), etag: nil, at: Date(timeIntervalSince1970: Double(1000 + i)))
      // Modification times a second apart (the file system's resolution).
      let f = try FileManager.default.contentsOfDirectory(at: cache.dir!, includingPropertiesForKeys: nil)
        .first { (try? Data(contentsOf: $0))?.suffix(900) == Data(repeating: UInt8(i), count: 900) }
      if let f { try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: Double(1000 + i))], ofItemAtPath: f.path) }
    }
    let fresh = ResponseCache(dir: cache.dir)
    #expect(fresh.answer("api/v1/k9") != nil, "the newest stays")
    #expect(fresh.answer("api/v1/k0") == nil, "the oldest went")
    let total = try FileManager.default.contentsOfDirectory(at: cache.dir!, includingPropertiesForKeys: [.fileSizeKey])
      .reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    #expect(total <= 4000)
  }

  @Test func eachAccountHasItsOwnFolderAndSigningOutRemovesIt() throws {
    let root = Self.tempDir()
    let a = AccountFiles(root: root, session: Session(server: "https://a.example", token: "one", ownerName: "", botName: ""))
    let b = AccountFiles(root: root, session: Session(server: "https://a.example", token: "two", ownerName: "", botName: ""))
    #expect(a.dir != b.dir)
    #expect(!a.dir.path.contains("one"), "the token never names a folder")
    ResponseCache(dir: a.responses).put("api/v1/chats", body: Data("{}".utf8), etag: nil)
    #expect(ResponseCache(dir: a.responses).answer("api/v1/chats") != nil)
    #expect(ResponseCache(dir: b.responses).answer("api/v1/chats") == nil)
    a.remove()
    #expect(!FileManager.default.fileExists(atPath: a.dir.path))
  }

  // MARK: freshness

  @Test func aPlaceShowsWhatIsKeptAtOnceThenTheServersAnswer() async throws {
    NetStub.reset(Self.server(["Old"], etag: nil))
    let dir = Self.tempDir()
    _ = try await NetStub.client(cache: ResponseCache(dir: dir)).inbox()
    NetStub.reset(Self.server(["Old", "New"], etag: nil))
    let gw = NetStub.client(cache: ResponseCache(dir: dir))
    let f = Freshness()
    var shown: [[String]] = []
    await f.load({ try await gw.inbox() }) { shown.append($0.map(\.title)) }
    #expect(shown == [["Old"], ["Old", "New"]])
    #expect(f.state == .fresh)
    #expect(f.indicator == nil)
  }

  @Test func offlineAPlaceKeepsWhatItShowsAndSaysHowOldItIs() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    _ = try await NetStub.client(cache: cache).inbox()
    let saved = try #require(cache.answer("api/v1/inbox?limit=200")).savedAt
    NetStub.reset(.offline)
    let f = Freshness()
    var shown: [String] = []
    await f.load({ try await NetStub.client(cache: cache).inbox() }) { shown = $0.map(\.title) }
    #expect(shown == ["Kept"])
    #expect(f.state == .offline)
    #expect(f.indicator == .offline(since: saved))
    #expect(f.problem == nil)
  }

  /// What is kept is shown before the server is asked, with no indicator until the load has run past `slowAfter`, then
  /// "Updating…"; timed out, the kept copy as offline. Checked by the order of what happens, not by how long it took: on
  /// a busy Mac every timer here ran late by seconds.
  @Test func hangingAPlaceShowsWhatIsKeptNeverASpinnerAndUpdatingOnlyAfterASecond() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    _ = try await NetStub.client(cache: cache).inbox()
    NetStub.reset(.hang)
    for slowAfter in [Duration.seconds(3600), .milliseconds(50)] {
      let f = Freshness()
      f.slowAfter = slowAfter
      var shown: [String] = [], done = false
      let load = Task {
        await f.load({ try await NetStub.client(cache: cache, timeouts: .init(read: 2, connect: 2, mutation: 2, transfer: 2)).inbox() }) { shown = $0.map(\.title) }
        done = true
      }
      while shown.isEmpty || !f.loading, !done { try await Task.sleep(for: .milliseconds(10)) }
      #expect(shown == ["Kept"] && !done, "shown before the server answers")
      #expect(f.hasData && f.loading)
      if slowAfter > .seconds(60) {
        try await Task.sleep(for: .milliseconds(20))
        #expect(f.indicator == nil && !done, "a refresh that has not run past slowAfter shows nothing")
      } else {
        while !f.slow, !done { try await Task.sleep(for: .milliseconds(10)) }
        #expect(f.indicator == .updating && !done, "past slowAfter, still waiting: Updating")
      }
      await load.value
      #expect(shown == ["Kept"])
      #expect(f.state == .offline, "timed out: the kept copy, as offline")
      if case .offline = f.indicator {} else { Issue.record("expected the offline indicator, got \(String(describing: f.indicator))") }
    }
  }

  @Test func withNothingKeptAFailedLoadIsAProblemInTheContractsWords() async throws {
    NetStub.reset(.offline)
    let f = Freshness()
    await f.load({ try await NetStub.client(cache: ResponseCache(dir: Self.tempDir())).inbox() }) { _ in Issue.record("nothing to show") }
    #expect(f.problem == .offline)
    #expect(Freshness.text(.offline) == "You're offline. This page hasn't been saved on this device yet.")
    #expect(f.indicator == nil)

    NetStub.reset(.hang)
    let g = Freshness()
    await g.load({ try await NetStub.client(cache: nil).inbox() }) { _ in }
    #expect(g.problem == .timedOut("The server didn't answer in 1 s."))
    #expect(Freshness.tryAgainLabel == "Try Again")

    NetStub.reset(.serve { _ in (403, Data(#"{"error":"Owner only"}"#.utf8), [:]) })
    let h = Freshness()
    await h.load({ try await NetStub.client(cache: nil).inbox() }) { _ in }
    #expect(h.problem == .server("Owner only"))
  }

  @Test func aServerErrorOverKeptDataIsCouldntUpdateWithRetry() async throws {
    NetStub.reset(Self.server(["Kept"], etag: nil))
    let cache = ResponseCache(dir: Self.tempDir())
    let gw = NetStub.client(cache: cache)
    let f = Freshness()
    var shown: [String] = []
    await f.load({ try await gw.inbox() }) { shown = $0.map(\.title) }
    NetStub.set(.serve { _ in (500, Data(#"{"error":"boom"}"#.utf8), [:]) })
    await f.retry()
    #expect(shown == ["Kept"])
    #expect(f.indicator == .failed)
    #expect(Freshness.text(.failed) == "Couldn't update")
    #expect(Freshness.retryLabel == "Retry")
    // Retry once the server is back: fresh, hidden.
    NetStub.set(Self.server(["Kept", "More"], etag: nil))
    await f.retry()
    #expect(shown == ["Kept", "More"])
    #expect(f.indicator == nil)
  }

  @Test func theOfflineWordsSayTheAgeOfWhatIsShown() {
    #expect(Freshness.offlineText(age: 20) == "Offline · updated just now")
    #expect(Freshness.offlineText(age: 5 * 60 + 10) == "Offline · updated 5 min ago")
    #expect(Freshness.offlineText(age: 3 * 3600 + 5) == "Offline · updated 3 h ago")
    #expect(Freshness.offlineText(age: 2 * 86400 + 5) == "Offline · updated 2 days ago")
    #expect(Freshness.text(.offline(since: Date(timeIntervalSince1970: 0)), now: Date(timeIntervalSince1970: 300)) == "Offline · updated 5 min ago")
    #expect(Freshness.text(.updating) == "Updating…")
  }
}
}
