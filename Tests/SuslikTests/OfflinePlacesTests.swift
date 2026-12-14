import AppKit
import SwiftUI
import Synchronization
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

// feature: offline.cache
/// Every main place opened from what this Mac kept, with the gateway gone (every request refused at once) and with a
/// gateway that never answers: each shows its content at once (not blank), never a spinner, and the one freshness
/// indicator ("Offline · updated …", or "Updating…" once a refresh takes over a second). The cache is filled by a
/// first launch against the demo server (DemoServer below); the second launch reads it from disk.
/// Parent of the suites that use DemoServer (one mode at a time).
@Suite(.serialized) struct DemoServerTests {}

extension DemoServerTests {
@MainActor @Suite struct OfflinePlacesTests {
  static let session = Session(server: "https://demo.test/app", token: "t0k", ownerName: "Alex", botName: "Суслик")

  /// One place: its view, the freshness behind its indicator, and whether its model holds what it shows.
  struct Place {
    let name: String
    let view: AnyView
    let sources: [Freshness]
    let shows: () -> Bool
  }

  /// A launch on [mode]'s gateway, from what [dir] kept (the folder of the account's files).
  /// [token]: what its requests carry (DemoServer.hung tells a test's own apart); [now]: its clock for how long the
  /// server counts as away.
  static func launch(_ dir: URL, timeouts: GatewayClient.Timeouts = .standard, token: String = session.token,
                     now: @escaping @Sendable () -> Date = { Date() }) -> (Store, Sections, FilesModel, ConnectionsModel) {
    let files = AccountFiles(dir: dir)
    let gw = GatewayClient(server: session.server, token: token, protocols: [DemoServer.self], cache: ResponseCache(dir: files.responses),
                           timeouts: timeouts, now: now)
    let store = Store(session: session, backend: gw, outbox: Outbox(url: nil))
    store.useKept(url: files.store)
    let model = FilesModel(backend: gw, defaults: UserDefaults(suiteName: "offline-places-\(UUID().uuidString)")!)
    return (store, Sections(store: store), model, ConnectionsModel(backend: gw))
  }

  static func places(_ store: Store, _ sections: Sections, _ files: FilesModel, _ connections: ConnectionsModel) -> [Place] {
    func page(_ v: some View) -> AnyView { AnyView(v.environment(sections).environment(\.backend, store.backend)) }
    let chat = store.chat(101) ?? Chat(id: 101, title: "")
    return [
      Place(name: "chats", view: page(SidebarView(store: store, selection: .constant(nil), chosen: .constant([]), place: .constant(.all),
                                                  finder: SearchPaletteModel(backend: store.backend, presentation: .list))),
            sources: RootView.freshness(for: .all, store: store, sections: sections, files: files), shows: { !store.chats.isEmpty }),
      Place(name: "chat", view: page(ChatView(store: store, chat: chat, inspector: .constant(nil))),
            sources: RootView.freshness(for: .all, store: store, sections: sections, files: files), shows: { !(store.messages[101] ?? []).isEmpty }),
      Place(name: "inbox", view: page(InboxList(sections: sections)), sources: sections.freshness(for: .inbox), shows: { !sections.inbox.isEmpty }),
      // Asks' cards, as its detail shows them (its list's two rows read the same answers).
      Place(name: "asks", view: page(AsksDetail(sections: sections)), sources: sections.freshness(for: .asks),
            shows: { store.circles.asksAnswer != nil && !store.circles.openCards.isEmpty }),
      Place(name: "meetings", view: page(MeetingsList(sections: sections)), sources: sections.freshness(for: .meetings),
            shows: { !sections.recordings.isEmpty }),
      Place(name: "recording", view: page(RecordingPage(sections: sections, id: "rec_kickoff")), sources: [sections.recordingFresh],
            shows: { sections.details["rec_kickoff"] != nil }),
      Place(name: "people", view: page(PeopleList(sections: sections)), sources: sections.freshness(for: .people), shows: { !sections.people.isEmpty }),
      Place(name: "person", view: page(PersonPage(sections: sections, id: "v_marcus")), sources: [sections.personFresh],
            shows: { sections.personFresh.hasData }),
      Place(name: "notes", view: page(NotesList(sections: sections)), sources: sections.freshness(for: .notes), shows: { sections.notesRoot != nil }),
      Place(name: "note", view: page(NotePage(sections: sections, path: "Projects/Notes on item 1.md")), sources: [sections.noteFresh],
            shows: { sections.noteFresh.hasData }),
      Place(name: "map", view: page(PlacesList(sections: sections)), sources: sections.freshness(for: .map), shows: { !sections.recordings.isEmpty }),
      Place(name: "files", view: page(FilesBrowser(store: store, model: files)), sources: RootView.freshness(for: .files, store: store, sections: sections, files: files),
            shows: { !files.all.isEmpty }),
      Place(name: "favourites", view: page(FavouritesList(store: store, selection: .constant(nil))),
            sources: RootView.freshness(for: .favourites, store: store, sections: sections, files: files), shows: { !store.favourites.isEmpty }),
      Place(name: "graphs", view: page(GraphPage(sections: sections, tab: .circles)), sources: sections.freshness(for: .graphs),
            shows: { sections.graphs.circles.value != nil }),
      // The import's status (MemoryImportFeed) and data health, as RootView shows them.
      Place(name: "memory", view: page(MemoryPage(sections: sections)),
            sources: RootView.freshness(for: .section(.memory), store: store, sections: sections, files: files),
            shows: { MemoryImportFeed.shared.freshness.hasData && sections.graphs.health.value != nil }),
    ]
  }

  /// [place] drawn as RootView draws it (its indicator over its foot), [settle] seconds after it appears.
  /// [place] drawn after [settle] seconds, or, with [until], as soon as that holds (at most [settle] seconds).
  /// [place] drawn in a window once `done` holds and (with `quiet`) no spinner is left, waiting at most `settle` seconds;
  /// what it then shows, and its spinners. A spinner is looked for until it goes, not once after a fixed time: on a busy
  /// Mac a picture still decoding or a kept page still being read showed one 100 ms after the place held (2026-12-05,
  /// "chat: 1 spinner(s)", "notes: 1 spinner(s)"), gone a moment later. One that stays the minute is a place loading.
  static func draw(_ place: Place, settle: Double, quiet: Bool = true, until done: (() -> Bool)? = nil) async -> (rep: NSBitmapImageRep?, spinners: Int) {
    _ = NSApplication.shared
    let size = NSSize(width: 520, height: 640)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let footer = place.name == "inbox" ? RootView.indicatorFooter(.section(.inbox)) : 0
    let host = NSHostingView(rootView: place.view.freshness(place.sources, footer: footer).frame(width: size.width, height: size.height)
      .background(Color(nsColor: .windowBackgroundColor)))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let end = ContinuousClock.now + .seconds(settle)
    func calm() -> Bool {
      host.layoutSubtreeIfNeeded()
      return !quiet || spinning(in: host) == 0
    }
    while ContinuousClock.now < end {
      if (done?() ?? true) && calm() {
        // What the place shows once it holds: one more pass of its tasks and layout, and still no spinner after it.
        try? await Task.sleep(for: .milliseconds(100))
        if (done?() ?? true) && calm() { break }
      }
      try? await Task.sleep(for: .milliseconds(20))
    }
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds)
    if let rep { host.cacheDisplay(in: host.bounds, to: rep) }
    let spinners = spinning(in: host)
    window.close()
    return (rep, spinners)
  }

  /// Spinners on screen (SwiftUI's ProgressView draws one with AppKit's progress indicator).
  static func spinning(in view: NSView) -> Int {
    let mine = (view as? NSProgressIndicator).map { !$0.isHidden && $0.alphaValue > 0 && $0.style == .spinning ? 1 : 0 } ?? 0
    return view.subviews.reduce(mine) { $0 + spinning(in: $1) }
  }

  /// The first launch, online: every place loads once, so the next launch has it all kept. Each place is drawn until it
  /// shows what it loaded, not for a fixed time: on a busy Mac (two runs at once) a place could still be loading when
  /// its window closed, its request went with it, and the offline launch then had nothing kept for that place.
  static func fill(_ dir: URL) async {
    DemoServer.mode(.serve)
    let (store, sections, files, connections) = launch(dir)
    await store.refresh()
    await store.loadFavourites()
    await store.open(101, markRead: false)
    store.keepNow()
    sections.graphs.available = true
    // The graphs' circles first: their place shows them, and it waits for what it shows.
    await sections.graphs.load(.circles)
    for p in places(store, sections, files, connections) {
      _ = await draw(p, settle: 60, quiet: false, until: p.shows)
      if !p.shows() { Issue.record("\(p.name): nothing loaded online in a minute, so nothing is kept for the offline launch") }
    }
    store.keepNow()
  }

  static func tempDir() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("offline-places-\(UUID().uuidString)", isDirectory: true)
  }

  @Test func offlineEveryPlaceShowsWhatWasKeptWithTheIndicatorAndNoSpinner() async throws {
    let dir = Self.tempDir()
    await Self.fill(dir)
    DemoServer.mode(.offline)
    let (store, sections, files, connections) = Self.launch(dir)
    sections.graphs.available = true
    #expect(!store.chats.isEmpty, "the chat list is there before anything is asked")
    var report: [String] = []
    for p in Self.places(store, sections, files, connections) {
      // Drawn once it says offline with what it kept (every request is refused at once: only a busy Mac's main thread
      // makes that take long); the chats' places say it after the refresh below.
      let chats = ["chats", "chat", "favourites"].contains(p.name)
      let (rep, spinners) = await Self.draw(p, settle: 60, quiet: p.name != "settings-connections", until: chats ? p.shows : {
        if case .offline? = Freshness.indicator(of: p.sources) { return p.shows() } else { return false }
      })
      if chats { await store.refresh() }
      let rep2 = rep
      let ok = p.shows()
      let content = rep2.map { Offscreen.ink($0, in: CGRect(x: 0, y: 40, width: 520, height: 480)) } ?? 0
      let indicator = Freshness.indicator(of: p.sources)
      let foot = p.name == "inbox" ? RootView.indicatorFooter(.section(.inbox)) : 0
      let capsule = rep2.map { Offscreen.ink($0, in: CGRect(x: 160, y: 590 - foot, width: 200, height: 40)) } ?? 0
      if !["chats", "chat", "favourites"].contains(p.name), capsule < 0.01 { report.append("\(p.name): no indicator drawn at its foot (\(capsule))") }
      if !ok { report.append("\(p.name): shows nothing (blank)") }
      if content < 0.01 { report.append("\(p.name): no ink in its content (\(content))") }
      // (Connections' rows show a switch or sign-in under way with a spinner of their own: not a page loading.)
      if spinners > 0, p.name != "settings-connections" { report.append("\(p.name): \(spinners) spinner(s)") }
      if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] { try? Offscreen.write(rep2, "\(dir)/offline-\(p.name).png") }
      if case .offline? = indicator {} else if !chats {
        // A minute without saying offline: the places after it would each take their minute too.
        report.append("\(p.name): indicator \(String(describing: indicator)), expected offline")
        break
      }
    }
    #expect(report.isEmpty, "\(report.joined(separator: "\n"))")
    // The chats' indicator after the refresh that found no server.
    if case .offline? = Freshness.indicator(of: [store.chatsFreshness]) {} else { Issue.record("chats: \(String(describing: store.chatsFreshness.indicator))") }
  }

  @Test func hangingEveryPlaceShowsWhatWasKeptAndOnlyUpdatingNoSpinner() async throws {
    let dir = Self.tempDir()
    await Self.fill(dir)
    DemoServer.mode(.hang)
    // A time limit longer than any walk: no request runs out, every place is still asking.
    let (store, sections, files, connections) = Self.launch(dir, timeouts: .init(read: 3600, connect: 3600, mutation: 3600, transfer: 3600))
    sections.graphs.available = true
    var report: [String] = []
    for p in Self.places(store, sections, files, connections) where !["chats", "chat", "favourites"].contains(p.name) {
      // Drawn once it says "Updating…" (a load past a second) over what it kept; a minute without that is a place
      // that shows something else while it waits.
      let (rep, spinners) = await Self.draw(p, settle: 60, quiet: p.name != "settings-connections") { Freshness.indicator(of: p.sources) == .updating && p.shows() }
      let content = rep.map { Offscreen.ink($0, in: CGRect(x: 0, y: 40, width: 520, height: 480)) } ?? 0
      let foot = p.name == "inbox" ? RootView.indicatorFooter(.section(.inbox)) : 0
      let capsule = rep.map { Offscreen.ink($0, in: CGRect(x: 160, y: 590 - foot, width: 200, height: 40)) } ?? 0
      if !p.shows() { report.append("\(p.name): shows nothing (blank)") }
      if content < 0.01 { report.append("\(p.name): no ink in its content (\(content))") }
      if spinners > 0, p.name != "settings-connections" { report.append("\(p.name): \(spinners) spinner(s)") }
      if capsule < 0.01 { report.append("\(p.name): no indicator drawn at its foot (\(capsule))") }
      if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] { try? Offscreen.write(rep, "\(dir)/hanging-\(p.name).png") }
      if Freshness.indicator(of: p.sources) != .updating {
        // A minute without "Updating…": the places after it would each take their minute too.
        report.append("\(p.name): indicator \(String(describing: Freshness.indicator(of: p.sources))), expected Updating…")
        break
      }
    }
    #expect(report.isEmpty, "\(report.joined(separator: "\n"))")
  }

  /// The server hangs (a dead network: no refusal, no answer, the time limit ends it). The first request to run out
  /// of time tells every place opened after it: each says "Offline · updated …" from what it kept, without a request
  /// of its own waiting out a time limit (the captures of 2026-11-26: Notes, Meetings, Inbox and Memory said
  /// "Updating…" for 20 s and more, a page that loads in two steps waiting twice). Checked by what each waited for,
  /// not by the clock (on a busy Mac a page's first frame alone can take longer than a time limit): the refresh sends
  /// one request to the server, and once it has run out the limits are an hour, so a place that waited for a request
  /// of its own would never say offline. The client's clock stands still from then on, so the 30 s in which the server
  /// counts as away do not run out under a slow test either.
  @Test func afterTheTimeLimitEveryPlaceSaysOfflineAtOnce() async throws {
    let dir = Self.tempDir()
    await Self.fill(dir)
    DemoServer.mode(.hang)
    let limit = 3.0
    let token = "t0k-\(UUID().uuidString)"
    let clock = Mutex<Date?>(nil)
    let (store, sections, files, connections) = Self.launch(dir, timeouts: .init(read: limit, connect: limit, mutation: limit, transfer: limit),
                                                            token: token, now: { clock.withLock { $0 } ?? Date() })
    sections.graphs.available = true
    // The launch's refresh: its chat list runs out after the time limit and the chats say offline; the folders and
    // tidy up's view are then the kept ones, not a second and a third wait.
    let before = DemoServer.hung(token: token).count
    await store.refresh()
    let refresh = Array(DemoServer.hung(token: token).dropFirst(before))
    #expect(refresh.filter { $0 == "GET api/v1/chats" }.count == 1 && !refresh.contains("GET api/v1/folders") && !refresh.contains("GET api/v1/tidy"),
            "the refresh waited out one time limit per request: \(refresh)")
    if case .offline? = Freshness.indicator(of: [store.chatsFreshness]) {} else { Issue.record("chats: \(String(describing: store.chatsFreshness.indicator))") }
    clock.withLock { $0 = Date() }
    (store.backend as? GatewayClient)?.timeouts = .init(read: 3600, connect: 3600, mutation: 3600, transfer: 3600)
    var report: [String] = []
    for p in Self.places(store, sections, files, connections) {
      // Offline from what it kept; a place still waiting after a minute waits for the server (the hour).
      let (rep, spinners) = await Self.draw(p, settle: 60) {
        if case .offline? = Freshness.indicator(of: p.sources) { return p.shows() } else { return false }
      }
      let content = rep.map { Offscreen.ink($0, in: CGRect(x: 0, y: 40, width: 520, height: 480)) } ?? 0
      if !p.shows() { report.append("\(p.name): shows nothing (blank)") }
      if content < 0.01 { report.append("\(p.name): no ink in its content (\(content))") }
      if spinners > 0 { report.append("\(p.name): \(spinners) spinner(s)") }
      if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] { try? Offscreen.write(rep, "\(dir)/timed-out-\(p.name).png") }
      if case .offline? = Freshness.indicator(of: p.sources) {} else {
        // It waits for the server: the places after it would each wait their minute too.
        report.append("\(p.name): indicator \(String(describing: Freshness.indicator(of: p.sources))) after a minute, expected offline at once")
        break
      }
    }
    #expect(report.isEmpty, "\(report.joined(separator: "\n"))")
  }

  @Test func everyPlaceIsInTheList() {
    let (store, sections, files, connections) = Self.launch(Self.tempDir())
    let names = Set(Self.places(store, sections, files, connections).map(\.name))
    for s in SectionPlace.allCases {
      #expect(names.contains(s == .inbox ? "inbox" : s.rawValue), "\(s.rawValue) has no offline check")
    }
  }
}

}

/// The demo server behind a real GatewayClient (URLSession, the cache, ETags absent): its sections answer as the
/// demo does; chats, messages, favourites and files are the demo's, as JSON. Or no server, or one that never answers.
final class DemoServer: URLProtocol, @unchecked Sendable {
  enum Mode: Sendable { case serve, offline, hang }
  private static let state = Mutex<Mode>(.serve)
  nonisolated(unsafe) static let demo = DemoBackend(wordDelay: 0)
  static func mode(_ m: Mode) { state.withLock { $0 = m } }
  /// The requests left hanging ("GET api/v1/chats"), with the token they were sent with: a test reads its own.
  private static let hangs = Mutex<[(token: String, request: String)]>([])
  static func hung(token: String) -> [String] { hangs.withLock { $0.filter { $0.token == token }.map(\.request) } }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    switch Self.state.withLock({ $0 }) {
    case .offline: client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost)); return
    case .hang:
      let token = request.value(forHTTPHeaderField: "Authorization").map { String($0.dropFirst("Bearer ".count)) } ?? ""
      let path = request.url.map { u in u.path.hasPrefix("/app/") ? String(u.path.dropFirst("/app/".count)) : String(u.path.dropFirst()) } ?? ""
      Self.hangs.withLock { $0.append((token, (request.httpMethod ?? "GET") + " " + path)) }
      return
    case .serve: break
    }
    let r = request
    var body = r.httpBody
    if body == nil, let s = r.httpBodyStream {
      s.open(); defer { s.close() }
      var d = Data(); var buf = [UInt8](repeating: 0, count: 4096)
      while s.hasBytesAvailable { let n = s.read(&buf, maxLength: buf.count); if n <= 0 { break }; d.append(buf, count: n) }
      body = d
    }
    let sent = body
    Task {
      let (code, data) = await Self.answer(r, body: sent)
      let resp = HTTPURLResponse(url: r.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
      client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: data)
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}

  static func answer(_ r: URLRequest, body: Data?) async -> (Int, Data) {
    let c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false)!
    let prefix = "/app/"
    let path = c.path.hasPrefix(prefix) ? String(c.path.dropFirst(prefix.count)) : String(c.path.dropFirst())
    let q = c.queryItems ?? []
    func v(_ k: String) -> String? { q.first { $0.name == k }?.value }
    func json(_ obj: some Encodable, _ key: String, extra: [String: Any] = [:]) -> Data {
      let inner = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(obj))) ?? []
      var o: [String: Any] = [key: inner]
      for (k, x) in extra { o[k] = x }
      return (try? JSONSerialization.data(withJSONObject: o)) ?? Data()
    }
    let method = r.httpMethod ?? "GET"
    do {
      if method == "GET", path == "api/v1/chats" { return (200, json(try await demo.chats(), "chats")) }
      if method == "GET", path == "api/v1/folders" { return (200, json(try await demo.folders().folders, "folders")) }
      if method == "GET", path == "api/v1/favourites" { return (200, json(try await demo.favourites(limit: 200), "favourites")) }
      if method == "GET", path == "api/v1/files" {
        let page = try await demo.files(kind: .all, query: "", chatId: v("chatId").flatMap(Int64.init), before: v("before"), limit: 500)
        return (200, json(page.files, "files", extra: page.next.map { ["next": $0] } ?? [:]))
      }
      if method == "GET", path.hasPrefix("api/v1/chats/"), path.hasSuffix("/messages"), let id = Int64(path.split(separator: "/")[3]) {
        let limit = Int(v("limit") ?? "50") ?? 50
        let page = if let a = v("after").flatMap(Int64.init) { try await demo.messages(chatId: id, after: a, limit: limit) }
                   else { try await demo.messages(chatId: id, before: v("before").flatMap(Int64.init), limit: limit) }
        return (200, json(page.messages, "messages", extra: ["hasMore": page.hasMore]))
      }
      if path.hasSuffix("/background") || path == "api/v1/background" { return (200, Data(#"{"items":[]}"#.utf8)) }
      if path == "api/v1/drafts" { return (200, Data(#"{"drafts":[]}"#.utf8)) }
      return (200, try await demo.sectionsData(method, path, query: q, body: body))
    } catch let e as GatewayError {
      return (e.status == 0 ? 500 : e.status, Data(#"{"error":"\#(e.message)"}"#.utf8))
    } catch {
      return (500, Data(#"{"error":"demo"}"#.utf8))
    }
  }
}
