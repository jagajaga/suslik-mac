import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: contours.review
// feature: contours.edit
// feature: contours.floors
// feature: contours.quote
// feature: statements.edit
// Memory ▸ Contours (ContoursModel, ContourQueue, the demo server's routes): the page's first run, the review queue's
// answers drawn at once and sent later under one key, the changes that need the server refused offline in its own
// words, conflicts, refusals and statements. Every contour, item and sentence is the demo's invented one.

/// The demo server's contours routes behind a switch: reachable or not, a status for the next request, and what it
/// was asked (with each write's Idempotency-Key).
final class ContourServer: SectionsBackend, @unchecked Sendable {
  struct Asked: Equatable { var method: String; var path: String; var key: String? }
  let demo = DemoBackend(wordDelay: 0)
  private let state = Mutex<(down: Bool, next: [GatewayError], asked: [Asked], body: [String: Data])>((false, [], [], [:]))

  var asked: [Asked] { state.withLock { $0.asked } }
  var writes: [Asked] { asked.filter { $0.method != "GET" } }
  func down(_ on: Bool = true) { state.withLock { $0.down = on } }
  func fail(_ e: GatewayError) { state.withLock { $0.next.append(e) } }
  /// The last body sent to [path].
  func body(_ path: String) -> J { state.withLock { $0.body[path] }.flatMap { try? J.parse($0) } ?? J(nil) }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let key = Idempotency.key
    let failure = state.withLock { s -> GatewayError? in
      s.asked.append(Asked(method: method, path: path, key: method == "GET" ? nil : key))
      if let body { s.body[path] = body }
      if s.down { return GatewayError(status: 0, message: "offline", urlCode: .notConnectedToInternet) }
      return s.next.isEmpty ? nil : s.next.removeFirst()
    }
    if let failure { throw failure }
    return try await demo.sectionsData(method, path, query: query, body: body)
  }
}

@MainActor @Suite struct ContoursTests {
  static let health = "ct_hq4m7xke", money = "ct_mn2r5wpa", tastes = "ct_ts5v4nby", papers = "ct_lg3p6dre"

  func ready() async -> (ContourServer, ContoursModel) {
    let s = ContourServer()
    await s.demo.showContours(.ready)
    let m = ContoursModel(backend: s)
    await m.load()
    return (s, m)
  }

  // MARK: reading

  @Test func readsThePageAsTheContractWritesIt() throws {
    let json = #"""
    {"state":"labelling","title":"Contours","text":"Your labels.","banner":{"text":"Sorting.","tone":"warning"},
     "estimate":null,"progress":{"done":3400,"total":12000,"text":"3,400 of 12,000 items sorted"},
     "action":null,"contours":[{"id":"ct_aaaaaaaa","name":"Work","description":"Work things","version":3,"items":1234,"queue":4,
       "shares":{"floor":0.2,"model":0.7,"owner":0.1},"line":"1,234 items · 4 to check",
       "flags":[{"id":"never_out","label":"Never leaves","on":true,"help":"Nothing leaves."}],"badges":["Never leaves"]}],
     "unsorted":{"items":8600,"queue":20,"name":"Not sorted yet","line":"8,600 items · 20 to check"},
     "links":[{"id":"statements","title":"Things","line":"3"}],"cost":{"usd":0.42,"text":"About $0.42"},
     "words":{"save":"Save","needsServer":"Needs the server."},"updated":1795620000}
    """#
    let p = try ContoursPage.parse(Data(json.utf8))
    #expect(p.state == .labelling && p.banner?.warning == true && p.progress?.fraction == 3400.0 / 12000)
    #expect(p[id: "ct_aaaaaaaa"]?.version == 3 && p[id: "ct_aaaaaaaa"]?.flag(ContourFlag.neverOut)?.on == true)
    #expect(p.contours.first?.shares?.model == 0.7 && p.unsorted?.queue == 20 && p.link("statements")?.title == "Things")
    #expect(p.words["needsServer"] == "Needs the server." && p.words["absent"] == "")
    #expect(p.updated == Date(timeIntervalSince1970: 1_795_620_000))
    // A state this app does not know is drawn as the list, never said as it came; a missing field is empty.
    let odd = try ContoursPage.parse(Data(#"{"state":"recounting","contours":[{"name":"no id"}]}"#.utf8))
    #expect(odd.state == .ready && odd.contours.isEmpty && odd.title.isEmpty && odd.words.map.isEmpty)
  }

  /// Every key the screens read is one the demo server sends (the list the server is asked to send too).
  @Test func theDemoSaysEveryWordTheScreensRead() async throws {
    let (_, m) = await ready()
    let words = try #require(m.page?.words)
    #expect(ContourWords.keys.filter { words[$0].isEmpty }.isEmpty, "\(ContourWords.keys.filter { words[$0].isEmpty })")
  }

  @Test func aServerWithoutCirclesHasNoEntry() async throws {
    for status in [404, 403, 501] {
      let s = ContourServer()
      s.fail(GatewayError(status: status, message: "Not found"))
      let m = ContoursModel(backend: s)
      await m.load()
      #expect(m.available == false && m.page == nil, "\(status)")
    }
    let (_, m) = await ready()
    #expect(m.available == true && m.page?.title == "Contours")
  }

  @Test func eachStateShowsItsStep() {
    func parts(_ s: ContoursPage.State, action: String? = nil) -> [ContoursHome.Part] {
      var p = ContoursPage(state: s, title: "T", banner: .init(text: "b", warning: false),
                           estimate: .init(items: 1, seconds: 1, usd: 1, text: "e"), progress: .init(done: 1, total: 2, text: "p"),
                           action: action.map { .init(id: $0, label: "Go") }, contours: [Contour(id: "ct_a", name: "A")],
                           unsorted: .init(items: 1, queue: 1, name: "N", line: "l"), links: [.init(id: "floors", title: "F", line: "")],
                           cost: .init(usd: 1, text: "c"), words: ContourWords(["addContour": "Add"]))
      p.state = s
      return ContoursHome.parts(p)
    }
    #expect(parts(.start, action: "propose") == [.banner, .estimate, .action])
    #expect(parts(.proposing) == [.banner, .waiting])
    #expect(parts(.proposal, action: "proposal") == [.banner, .action])
    #expect(parts(.floors, action: "floors") == [.banner, .action, .contours, .unsorted, .links, .add, .cost])
    #expect(parts(.labelling) == [.banner, .progress, .contours, .unsorted, .links, .add, .cost])
    #expect(parts(.ready) == [.banner, .contours, .unsorted, .links, .add, .cost])
    // An action this app does not know is not offered.
    #expect(!parts(.ready, action: "dance").contains(.action))
    #expect(ContoursHome.action("propose") == .propose && ContoursHome.action("floors") == .open(.floors))
  }

  @Test func routesSurviveALink() {
    for r: ContourRoute in [.page, .proposal, .floors, .statements, .contour("ct_hq4m7xke"), .review("unsorted"), .review("ct_a"), .quote(nil), .quote("ct_b")] {
      #expect(ContourRoute(rawValue: r.rawValue) == r, "\(r.rawValue)")
    }
    #expect(ContourRoute(rawValue: "contour-") == nil && ContourRoute(rawValue: "overview") == nil)
  }

  @Test func timesAreSaidInThisDevicesZone() {
    let at = Date(timeIntervalSince1970: 1_795_620_000)   // 2026-11-25 15:20 UTC
    let item = ContourItems.Item(ref: "edge:x", kind: "edge", sha256: "", text: "t", source: "Notes", at: at, contours: [], why: "", whyText: "",
                                 notes: [], quote: nil)
    func line(_ zone: String) -> String {
      var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!
      return ContoursHome.itemLine(item, now: at, calendar: c, locale: Locale(identifier: "en_GB"))
    }
    #expect(line("UTC") == "Notes · 15:20", "\(line("UTC"))")
    #expect(line("Asia/Tokyo") == "Notes · 00:20", "\(line("Asia/Tokyo"))")
  }

  /// A review item's contours wrap only between them, never inside a name or between it and its number; the number
  /// reads the same on the Mac and the iPhone.
  @Test func eachContourWithItsNumberStaysOnOneLine() {
    let item = ContourItems.Item(ref: "edge:x", kind: "edge", sha256: "", text: "t", source: "Gmail", at: nil,
                                 contours: [.init(id: "a", name: "Money", conf: 0.55, by: "model"), .init(id: "b", name: "Home and logistics", conf: 0.41, by: "model"),
                                            .init(id: "c", name: "Work", conf: 1, by: "floor")],
                                 why: "", whyText: "", notes: [], quote: nil)
    let line = ContoursHome.labels(item)
    #expect(line == "Money\u{00A0}55%\u{00A0}· Home\u{00A0}and\u{00A0}logistics\u{00A0}41%\u{00A0}· Work")
    #expect(line.components(separatedBy: " ").count == 3, "breakable only after each separator")
    #expect(ContoursHome.percent(0.2) == "20%" && ContoursHome.percent(0.005) == "1%" && ContoursHome.percent(1.4) == "100%")
  }

  // MARK: the review queue

  @Test func anAnswerLeavesTheQueueAtOnceOfflineAndGoesLaterUnderOneKey() async throws {
    let (s, m) = await ready()
    await m.loadReview(Self.money)
    let item = try #require(m.shownItems.first)
    s.down()
    await m.answer(item, .right)
    #expect(!m.shownItems.contains { $0.ref == item.ref }, "gone at once")
    #expect(m.isPending(item.ref) && m.queue.pending.count == 1)
    let key = try #require(m.queue.pending.first?.id)
    await m.send()                                        // still offline: it waits, the same key
    #expect(m.queue.pending.first?.id == key)
    s.down(false)
    await m.send()
    #expect(m.queue.isEmpty)
    let sent = s.writes.filter { $0.path == "api/v1/contours/labels" }
    #expect(sent.count == 3 && sent.allSatisfy { $0.key == key }, "every try under the click's key")
    #expect(s.body("api/v1/contours/labels")["items"].array.first?["do"].string == "right")
    await m.loadReview(Self.money)
    #expect(!m.shownItems.contains { $0.ref == item.ref }, "the server has it")
  }

  @Test func aStaleAnswerShowsTheQueueAgain() async throws {
    let (s, m) = await ready()
    await m.loadReview(Self.health)
    var item = try #require(m.shownItems.first)
    item.sha256 = "what it was before"
    let reads = s.asked.filter { $0.path.hasSuffix("/review") }.count
    await m.answer(item, .move, contour: Self.money)
    await until("the queue read again") { s.asked.filter { $0.path.hasSuffix("/review") }.count > reads }
    await until("the item back in it") { m.shownItems.contains { $0.ref == item.ref } }
  }

  @Test func aRefusedMarkSaysWhyAndIsPutBack() async throws {
    let (_, m) = await ready()
    await m.loadReview(Self.money)
    // Money may not be quoted: the server refuses the mark with its reason.
    var item = try #require(m.shownItems.first { $0.kind == "edge" })
    item.quote = .init(on: false, can: true, why: nil)
    await m.answer(item, .quote)
    #expect(m.notice?.text == "One of its contours may not be quoted." && m.notice?.bad == true)
    #expect(m.shownItems.first { $0.ref == item.ref }?.quote?.on == false)
  }

  @Test func aMarkIsDrawnAsMadeAndKeptByTheServer() async throws {
    let (_, m) = await ready()
    await m.search(Self.tastes, "window")
    let item = try #require(m.shownItems.first)
    #expect(item.quote?.can == true && item.quote?.on == false)
    await m.answer(item, .quote)
    #expect(m.shownItems.first?.quote?.on == true && m.notice == nil)
    await m.search(Self.tastes, "window seat")
    #expect(m.shownItems.first?.quote?.on == true)
    // Under 2 characters, nothing is asked.
    await m.search(Self.tastes, "w")
    #expect(m.items == nil)
  }

  // MARK: changes that need the server

  @Test func whatNeedsTheServerIsRefusedOfflineInItsOwnWords() async throws {
    let (s, m) = await ready()
    let needs = try #require(m.page?.words["needsServer"])
    #expect(!needs.isEmpty)
    let c = try #require(m.contour(Self.papers))
    s.down()
    #expect(await m.preview(.delete(c)) == nil)
    #expect(m.notice?.text == needs && m.notice?.bad == false)
    #expect(await m.apply(.describe(c, "Contracts and letters")) == false && m.notice?.text == needs)
    await m.propose()
    #expect(m.notice?.text == needs)
    #expect(await m.saveProposal([ContourDraft(name: "Work")]) == needs)
    #expect(m.queue.isEmpty, "none of them waits")
    s.down(false)
    let pv = try #require(await m.preview(.delete(c)))
    #expect(!pv.text.isEmpty && pv.confirm == "Delete" && !pv.narrows.isEmpty)
    #expect(await m.apply(.delete(c)))
    #expect(m.contour(Self.papers) == nil && m.page?.state == .labelling)
    #expect(s.writes.last?.key != nil, "with a key")
  }

  @Test func aRenameOfflineIsDrawnAtOnceAndSentLater() async throws {
    let (s, m) = await ready()
    let c = try #require(m.contour(Self.health))
    s.down()
    await m.rename(c, to: "Body")
    await m.setFlag(c, ContourFlag.quotableOk, on: true)
    #expect(m.contour(Self.health)?.name == "Body" && m.contour(Self.health)?.quotable == true)
    #expect(m.page?[id: Self.health]?.name == "Health", "the server's page is as it was")
    s.down(false)
    await m.send()
    #expect(m.queue.isEmpty && m.page?[id: Self.health]?.name == "Body" && m.page?[id: Self.health]?.quotable == true)
  }

  @Test func aConflictDrawsTheContourAsItIsNow() async throws {
    let (s, m) = await ready()
    let seen = try #require(m.contour(Self.money))
    // Another device gives it a new description meanwhile (its version goes up); this one still shows the old.
    _ = try await s.demo.sectionsData("PATCH", "api/v1/contours/\(Self.money)", query: [],
                                      body: JSONBody.data(["version": seen.version, "description": "Bills and savings"]))
    await m.rename(seen, to: "Finances")
    #expect(m.notice?.bad == true && m.notice?.text.isEmpty == false)
    let now = try #require(m.contour(Self.money))
    #expect(now.description == "Bills and savings" && now.version == seen.version + 1 && now.name == "Money", "as the server has it")
    // Merge, with the version it saw.
    let into = try #require(m.contour(Self.papers))
    #expect(await m.apply(.merge(now, into: into)))
    #expect(m.contour(Self.money) == nil && m.contour(Self.papers)?.flag(ContourFlag.neverOut)?.on == true)
  }

  // MARK: floors and statements

  @Test func aFloorConfirmedOfflineIsDrawnConfirmedAndSentLater() async throws {
    let s = ContourServer()
    await s.demo.showContours(.floors)
    let m = ContoursModel(backend: s)
    await m.load()
    await m.loadFloors()
    let open = try #require(m.shownFloors?.sources.first { !$0.confirmed })
    #expect(!open.suggested.isEmpty && open.reason != nil)
    s.down()
    await m.confirmFloor(open.id, open.suggested)
    #expect(m.shownFloors?.sources.first { $0.id == open.id }?.confirmed == true && m.isPending(open.id))
    s.down(false)
    await m.send()
    #expect(m.floors?.sources.first { $0.id == open.id }?.floor == open.suggested && !m.isPending(open.id))
  }

  @Test func aStatementThatNamesSomeoneIsRefusedInTheServersWords() async throws {
    let (s, m) = await ready()
    await m.loadStatements()
    let before = m.shownStatements
    let refusal = await m.saveStatement(id: nil, text: "Marcus Fairweather knows my door code.", contours: [Self.health])
    #expect(refusal == "A statement can only be about you. This one names someone else.")
    #expect(m.shownStatements == before && m.queue.isEmpty && m.notice == nil)
    // One about him, written offline: drawn at once, waiting; then sent.
    s.down()
    #expect(await m.saveStatement(id: nil, text: "I cycle to work.", contours: [Self.health]) == nil)
    let new = try #require(m.shownStatements.last)
    #expect(new.text == "I cycle to work." && new.line == "Health" && m.isPending(new.id))
    s.down(false)
    await m.send()
    #expect(m.statements?.statements.contains { $0.text == "I cycle to work." } == true && m.queue.isEmpty)
    // Deleted.
    let id = try #require(m.statements?.statements.last?.id)
    await m.deleteStatement(id)
    #expect(m.statements?.statements.contains { $0.id == id } == false)
  }

  @Test func aStatementWrittenOfflineAndDeletedBeforeItWentOutIsNeverSent() async throws {
    let (s, m) = await ready()
    await m.loadStatements()
    s.down()
    // A rename waits first (its try found no server), so the statement after it never goes out.
    await m.rename(try #require(m.contour(Self.health)), to: "Body")
    _ = await m.saveStatement(id: nil, text: "I like rain.", contours: [Self.tastes])
    let new = try #require(m.shownStatements.last)
    #expect(new.id.hasPrefix("new:") && m.isPending(new.id))
    await m.deleteStatement(new.id)
    #expect(!m.shownStatements.contains { $0.id == new.id } && m.queue.pending.count == 1)
    s.down(false)
    await m.send()
    #expect(!s.writes.contains { $0.path.hasPrefix("api/v1/statements") }, "never sent")
  }

  // MARK: the first run

  @Test func theFirstRunGoesFromTheEstimateToSorted() async throws {
    let s = ContourServer()
    await s.demo.showContours(.start)
    let m = ContoursModel(backend: s)
    m.proposingEvery = .milliseconds(5)
    await m.load()
    var p = try #require(m.page)
    #expect(p.state == .start && p.estimate?.text.isEmpty == false && ContoursHome.parts(p).contains(.action))
    await m.propose()
    #expect(m.page?.state == .proposing)
    await m.load(); await m.load()
    #expect(m.page?.state == .proposal)
    await m.loadProposal()
    let proposal = try #require(m.proposal)
    #expect(proposal.state == .ready && proposal.contours.count >= 6)
    // "May be quoted" starts off whatever the proposal suggests; "never leaves" as proposed; each with its reason.
    let drafts = proposal.contours.map(ContourDraft.init)
    #expect(proposal.contours.contains { $0.quotableOk.on } && drafts.allSatisfy { !$0.quotableOk && !$0.quotableOkReason.isEmpty })
    #expect(zip(proposal.contours, drafts).allSatisfy { $0.neverOut.on == $1.neverOut })
    // A list with an empty name: the server's words.
    #expect(await m.saveProposal(drafts + [ContourDraft()]) == "Every contour needs a name.")
    #expect(await m.saveProposal(Array(drafts.dropLast()) + [ContourDraft(name: "Sport", description: "Running and the gym")]) == nil)
    p = try #require(m.page)
    #expect(p.state == .floors && p.contours.contains { $0.name == "Sport" } && p.action?.id == "floors")
    await m.loadFloors()
    for src in m.floors?.sources ?? [] where !src.confirmed { await m.confirmFloor(src.id, src.suggested) }
    await m.load()
    #expect(m.page?.state == .labelling && m.page?.progress?.fraction ?? 0 < 1)
    for _ in 0..<4 { await m.load() }
    #expect(m.page?.state == .ready)
  }

  // MARK: the queue

  @Test func waitingChangesOutliveTheApp() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("contours-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let q = ContourQueue(url: url)
    q.add(ContourWrite(kind: .label, method: "POST", path: "api/v1/contours/labels", body: ["items": [["ref": "edge:a", "do": "right"]]],
                       target: "edge:a", slot: "label:edge:a:answer"))
    let w = q.add(ContourWrite(kind: .label, method: "POST", path: "api/v1/contours/labels", body: ["items": [["ref": "edge:a", "do": "also"]]],
                               target: "edge:a", slot: "label:edge:a:answer"))
    #expect(q.pending == [w], "a newer answer of the same item replaces one not sent")
    let again = ContourQueue(url: url)
    #expect(again.pending == [w] && again.pending.first?.json["items"].array.first?["do"].string == "also")
  }

  @Test func failuresAreTakenAsTheGatewayMeansThem() {
    func o(_ status: Int, _ body: String? = nil) -> ContourOutcome {
      ContourQueue.outcome(GatewayError(status: status, message: "Words.", body: body.map { Data($0.utf8) }))
    }
    #expect(ContourQueue.outcome(GatewayError(status: 0, message: "", urlCode: .timedOut)) == .later)
    for s in [401, 408, 429, 502, 503, 504, 520, 524, 530] { #expect(o(s) == .later, "\(s)") }
    #expect(o(409, #"{"error":"idempotency_in_progress"}"#) == .later)
    if case .conflict(let c, _) = o(409, #"{"error":"Changed.","contour":{"id":"ct_a","name":"A","version":4}}"#) { #expect(c?.version == 4) }
    else { Issue.record("a 409 with its contour is a conflict") }
    #expect(o(400, #"{"error":"Words.","code":"names_someone"}"#) == .refused("Words.", code: "names_someone"))
    #expect(o(500) == .refused("Words.", code: nil))
  }
}
