import Foundation
import Testing
@testable import SuslikKit

/// Each source's setup (feature: memory.sources): GET /api/v1/memory/sources read as docs/API.md "Memory sources" says,
/// what each source offers and what is not drawn, the changes and actions sent, a change the server refuses put back,
/// an action followed until it is over, and Data health's cards mapped to their source.
@MainActor @Suite struct MemorySourcesTests {
  static var neutral: MemorySourceList { get throws { try MemorySourceList.parse(Data(DemoMemorySources.neutral.utf8)) } }

  @Test func readsEverySource() throws {
    let l = try Self.neutral
    #expect(l.sources.map(\.id) == ["telegram", "whatsapp", "gmail", "meetings", "calendar", "contacts", "location", "notes", "garmin", "slack", "other"])
    #expect(l.updated == Date(timeIntervalSince1970: 1_795_686_862))

    let t = try #require(l["telegram"])
    #expect(t.label == "Telegram" && t.kind == .graph && t.status == "ok" && t.episodes == 12_345)
    #expect(t.oldest == "2019-01-01" && t.newest == "2026-11-25")
    let m = try #require(t.memory)
    #expect(m.on == true && m.since == nil && m.sinceOffered && m.priority == .normal && m.waitsFor == nil)
    #expect(m.schedule == "daily at 13:00" && m.lastRun?.ok == true && m.lastRun?.at == Date(timeIntervalSince1970: 1_795_608_940))
    #expect(m.canFeedNow && m.canRemove)
    let b = try #require(t.backup)
    #expect(b.word == "backup" && !b.isSync && b.on && b.schedule == "daily at 12:00" && b.newest == "2026-11-25" && b.canRunNow)
    #expect(t.connection == MemorySource.Link(id: "telegram", title: "Telegram account"))
    #expect(t.scope.map(\.id) == ["private", "groups", "groups-out", "groups-kept", "channels"])
    // The owner's rule, as its line says it.
    #expect(t.scope[1].rule == "Groups with more than 25 people are not backed up (your rule).")
    #expect(t.scope[2].items.count == 6 && t.scope[4].items.isEmpty)
    #expect(t.notes.count == 2 && t.behind == nil && t.upload == nil && t.actions.isEmpty)

    let w = try #require(l["whatsapp"])
    #expect(w.status == "stale" && w.behind?.reason == "phone-backup" && w.behind?.fix == nil)
    #expect(w.backup?.phones.map(\.needsKey) == [true, true, false] && w.backup?.phones.last?.backupDate == "2026-11-20")

    let g = try #require(l["gmail"])
    #expect(g.backup?.accounts == ["me@example.org", "work@example.com"] && g.backup?.newest == nil)
    #expect(g.memory?.sinceOffered == false && g.memory?.priority == .normal)
    // The mail filter is its own part: what is kept (a paragraph) and what is left out, by reason.
    #expect(g.filter.map(\.id) == ["filter", "dropped"] && g.included.isEmpty)
    #expect(g.filter[0].value.isEmpty && g.filter[0].rule?.hasPrefix("Mail between people is kept") == true)
    #expect(g.filter[1].value == "11,000" && g.filter[1].counts.count == 8)
    #expect(g.filter[1].counts.first == .init(reason: "app/service notification", threads: 4000))

    let cal = try #require(l["calendar"])
    #expect(cal.kind == .direct && cal.status == "outside" && cal.memory == nil && cal.backup?.isSync == true)
    #expect(l["location"]?.upload?.hasPrefix("On your phone:") == true && l["location"]?.connection == nil)
    #expect(l["slack"]?.memory == nil && l["slack"]?.backup == nil && l["slack"]?.notes.count == 2)
    let o = try #require(l["other"])
    #expect(o.kind == .other && o.namespaces.map(\.ns) == ["scratch", "import_old"] && o.namespaces[0].episodes == 19)
    #expect(o.namespaces[0].examples == ["A test note", "Another"] && o.namespaces[0].detail == "last written 2026-10-01")
  }

  /// A request followed to its job's end (docs/API.md "Memory sources" Request): when the job began and what a feed
  /// added; an older server's "done · started" is only the asking.
  @Test func readsARequestsRealOutcome() throws {
    let s = try MemorySource.parse(Data(#"""
    {"id":"garmin","label":"Garmin","status":"waiting","actions":{
     "feed-now":{"id":"a","state":"done","message":"nothing new","at":1796437560,"since":1796437500,"result":{"count":0,"unit":"day"},
                 "reason":"Garmin has no full day yet."},
     "backup-now":{"id":"b","state":"done","message":"started","at":1796437500},
     "remove":{"id":"c","state":"done","message":"","at":1796437500,"result":null}},
     "state":{"on":true,"feed":"waiting","why":"Nothing is in memory yet: the last feed added nothing.","fix":{"action":"feed-now","label":"Feed now"},
              "count":0,"unit":"day","newest":null,"oldest":null,"lastRun":{"at":1796437560,"ok":true,"reason":null},"runningSince":null,
              "nextRun":1796439360,"schedule":{"every":1800},"checkedAt":1796437500}}
    """#.utf8))
    let f = try #require(s.actions[.feedNow])
    #expect(f.started == Date(timeIntervalSince1970: 1_796_437_500) && f.added == 0 && f.unit == "day" && f.reason == "Garmin has no full day yet." && !f.onlyStarted)
    #expect(s.actions[.backupNow]?.onlyStarted == true && s.actions[.backupNow]?.added == nil)
    #expect(s.actions[.remove]?.resultSaid == true && s.actions[.remove]?.added == nil && s.actions[.feedNow]?.resultSaid == true
            && s.actions[.backupNow]?.resultSaid == false)
    let st = s.feedState
    #expect(st.given && st.on == true && st.feed == .waiting && st.fix == .feedNow && st.unit == "day" && st.every == 1800)
    #expect(st.nextRun == Date(timeIntervalSince1970: 1_796_439_360) && st.lastRun?.ok == true)
    #expect(try Self.neutral["garmin"]?.status == "waiting" && Self.neutral["garmin"]?.behind?.reason == "waiting")
  }

  /// From an older server without `state`: the one fallback builds it from the old fields.
  @Test func anOlderServersFieldsMakeTheSameState() throws {
    let old = try #require(try Self.neutral["garmin"])
    #expect(old.given == nil && old.feedState.feed == .waiting && old.feedState.on == true && old.feedState.unit == "item")
    #expect(old.feedState.why == old.behind?.text && old.feedState.fix == .feedNow)
    #expect(try Self.neutral["calendar"]?.feedState.feed == .direct && Self.neutral["other"]?.feedState.feed == .upload)
    #expect(try Self.neutral["whatsapp"]?.feedState.feed == .behind && Self.neutral["telegram"]?.feedState.feed == .current)
  }

  /// The demo server answers with `state` as the server's stateOf words it: Garmin fed and empty, then a feed that
  /// added nothing.
  @Test func theDemoSaysEachSourcesState() async throws {
    let d = DemoBackend(wordDelay: 0)
    var g = try #require(try await d.memorySources()?["garmin"])
    #expect(g.given?.feed == .waiting && g.given?.why == "Nothing is in memory yet: the runs so far found nothing to add.")
    await d.showSourceAction("garmin", "feed-now", "done")
    g = try #require(try await d.memorySources()?["garmin"])
    #expect(g.given?.why == "Nothing is in memory yet: the last feed added nothing." && g.actions[.feedNow]?.added == 0)
    #expect(g.actions[.feedNow]?.unit == "day")
  }

  /// Notes, fed by its job (notes-incremental): up to date with its switch on, whatever the graph's "manual" says, and
  /// its seven runs a day sent as times, the next one first (the server's own words are only "on a schedule").
  @Test func theDemoFeedsNotesOnASchedule() async throws {
    let d = DemoBackend(wordDelay: 0)
    let n = try #require(try await d.memorySources()?["notes"])
    #expect(n.given?.feed == .current && n.given?.on == true && n.given?.unit == "note")
    #expect(n.given?.daily.count == 7 && n.given?.nextRun == n.given?.daily.first && n.given?.every == nil)
    #expect(n.memory?.canFeedNow == true && n.memory?.schedule == "on a schedule")
    #expect(n.scope.first?.items == ["Diary", "Daily"])
    // its last run is its latest planned one, within the hours between two runs (at most 6), never a run long gone
    let ran = try #require(n.given?.lastRun?.at.timeIntervalSinceNow)
    #expect(ran <= 60 && ran >= -6 * 3600, "last run \(ran) s from now")
    // its one sentence said once: the header line; the folders card lists the folders, and no note repeats it
    #expect(n.how == "Your diary and notes are added to memory every few hours.")
    #expect(try n.rule(#require(n.scope.first)) == nil && n.notesShown.isEmpty)
    // another source's notes that say something new stay
    let tg = try #require(try await d.memorySources()?["telegram"])
    #expect(tg.notesShown == tg.notes && !tg.notes.isEmpty)
  }

  /// A line says again what was said: the same words, or them with a tail after a comma; never a different sentence.
  @Test func aSentenceIsSaidOnce() {
    let how = "Your diary and notes are added to memory every few hours."
    #expect(MemorySource.repeats(how, how))
    #expect(MemorySource.repeats(how, "your diary and notes are added to memory every few hours, from these folders."))
    #expect(!MemorySource.repeats(how, "Your diary is private."))
    #expect(!MemorySource.repeats("", "Anything."))
    #expect(!MemorySource.repeats("Backed up daily.", "Backed up daily and added to memory five times a day."))
  }

  /// Leniently: a missing part is not offered, an unknown word is left out, never a failure.
  @Test func readsLeniently() throws {
    let s = try MemorySource.parse(Data(#"""
    {"id":"telegram","label":"Telegram","kind":"graph","status":"off","episodes":5,"oldest":"","newest":"",
     "memory":{"on":false,"priority":"urgent"},"backup":{"word":"sync"},"behind":{"reason":"memory-off","text":"Feeding is off.","fix":{"action":"memory-on","label":"Turn on"}},
     "actions":{"backup-now":null,"feed-now":{"id":"a1","state":"running","message":"","at":1795686000},"remove":{"id":"b","state":"exploded"}},
     "future":{"x":1}}
    """#.utf8))
    #expect(s.oldest == nil && s.newest == nil && s.memory?.on == false && s.memory?.priority == nil && s.memory?.sinceOffered == false)
    #expect(s.backup?.isSync == true && s.backup?.on == true && s.scope.isEmpty && s.notes.isEmpty)
    #expect(s.behind == .init(reason: "memory-off", text: "Feeding is off.", fix: .memoryOn, fixLabel: "Turn on"))
    #expect(s.actions.keys.sorted { $0.rawValue < $1.rawValue } == [.feedNow] && s.busy && s.lastAction?.action == .feedNow)
  }

  /// Only what a source offers: Notes (fed by hand) has no Memory part but can be removed; Calendar, read directly, has
  /// neither; `other` removes namespace by namespace, never the whole.
  @Test func drawsOnlyWhatItOffers() throws {
    let l = try Self.neutral
    func s(_ id: String) throws -> MemorySource { try #require(l[id]) }
    #expect(try s("telegram").showsMemory && s("telegram").offersRemove && s("telegram").removableNamespaces.isEmpty)
    #expect(try s("notes").showsMemory && s("notes").offersRemove && s("notes").backup == nil)  // fed every few hours (server #19)
    #expect(try !s("calendar").showsMemory && !s("calendar").offersRemove)
    #expect(try !s("slack").showsMemory && !s("slack").offersRemove)
    #expect(try !s("other").offersRemove && s("other").removableNamespaces.count == 2)
    #expect(try s("meetings").showsMemory && s("meetings").memory?.priority == nil && s("meetings").backup == nil)
    var none = try s("telegram")
    none.memory?.canRemove = false
    #expect(!none.offersRemove)
  }

  @Test func changesAreTheContractsBodies() {
    #expect(MemorySourceChange.memory(false).body["memory"] as? Bool == false)
    #expect(MemorySourceChange.backup(true).body["backup"] as? Bool == true)
    #expect(MemorySourceChange.priority(.low).body["priority"] as? String == "low")
    #expect(MemorySourceChange.since("2018-01-01").body["since"] as? String == "2018-01-01")
    #expect(MemorySourceChange.since(nil).body["since"] is NSNull)
    #expect(SourceDay.string(SourceDay.date("2018-01-31")!) == "2018-01-31")
  }

  /// Data health's cards: by the server's `catalog`, else the catalog entry that gathers them, else by id.
  @Test func healthCardsFindTheirSource() throws {
    let l = try Self.neutral
    var groups = GraphHealth.Source(id: "groups", label: "Telegram groups")
    #expect(l.source(for: groups)?.id == "telegram")
    groups.catalog = "telegram"
    #expect(l.source(for: groups)?.id == "telegram")
    #expect(l.source(for: .init(id: "email", label: "Email"))?.id == "gmail")
    #expect(l.source(for: .init(id: "wagroups", label: "WhatsApp groups"))?.id == "whatsapp")
    #expect(l.source(for: .init(id: "other", label: "Other"))?.id == "other")
    let assistant = GraphHealth.Source(id: "assistant", label: "Suslik's own chat")
    #expect(l.source(for: assistant) == nil)
    #expect(l.source(for: assistant, catalog: [.init(id: "telegram", label: "Telegram", inGraph: true, graphSources: ["telegram", "assistant"])])?.id == "telegram")
  }

  // MARK: against the demo server

  static func demo() async throws -> (DemoBackend, MemorySourceList) {
    let d = DemoBackend(wordDelay: 0)
    return (d, try #require(try await d.memorySources()))
  }

  @Test func aChangeIsSentAndShownAtOnce() async throws {
    let (d, l) = try await Self.demo()
    let cache = MemorySourceCache(url: nil)
    cache.show(l)
    let e = MemorySourceEditor(source: try #require(l["gmail"]), backend: d, cache: cache)
    await e.set(.priority(.high))
    #expect(e.source.memory?.priority == .high && e.failure == nil && cache.list?["gmail"]?.memory?.priority == .high)
    await e.set(.memory(false))
    #expect(e.source.memory?.on == false && e.source.status == "off" && e.source.memory?.canFeedNow == false)
    #expect(try await d.memorySource("gmail").memory?.on == false)
    // The badge: a source he switched off is "off", never behind.
    await e.set(.backup(false))
    #expect(e.source.backup?.on == false && e.source.backup?.canRunNow == false)
  }

  @Test func aRefusedChangeIsPutBack() async throws {
    let (d, l) = try await Self.demo()
    let e = MemorySourceEditor(source: try #require(l["telegram"]), backend: d)
    let tomorrow = SourceDay.string(Date().addingTimeInterval(2 * 86_400), calendar: DemoMemorySources.utc)
    await e.set(.since(tomorrow))
    #expect(e.source.memory?.since == nil && e.failure == "since cannot be in the future")
    await e.set(.since("2018-01-01"))
    #expect(e.source.memory?.since == "2018-01-01" && e.failure == nil)
    // Gmail has no start date: the server says so, and nothing changes.
    let g = MemorySourceEditor(source: try #require(l["gmail"]), backend: d)
    await g.set(.since("2018-01-01"))
    #expect(g.source.memory?.since == nil && g.failure == "This source has no start date")
  }

  /// Back Up Now: queued, running, done, the source read again every few seconds while it is under way.
  @Test func anActionIsFollowedUntilItIsOver() async throws {
    let (d, l) = try await Self.demo()
    let e = MemorySourceEditor(source: try #require(l["whatsapp"]), backend: d)
    e.interval = .milliseconds(10)
    await e.act(.backupNow)
    #expect(e.source.actions[.backupNow]?.state == .queued && e.source.busy && e.source.lastAction?.action == .backupNow)
    let follow = Task { await e.follow() }
    for _ in 0..<200 where e.source.busy { try await Task.sleep(for: .milliseconds(10)) }
    follow.cancel()
    #expect(e.source.actions[.backupNow]?.state == .done && !e.source.busy)
    // Paused, it cannot run (the server's 409), and the words say why.
    await e.set(.backup(false))
    await e.act(.backupNow)
    #expect(e.failure == "The backup is paused: resume it first")
  }

  /// Remove from Memory: sent with the episodes he was shown; feeding is off at once; the source empties once done.
  @Test func removingTakesItOutOfMemory() async throws {
    let (d, l) = try await Self.demo()
    let t = try #require(l["telegram"])
    let e = MemorySourceEditor(source: t, backend: d)
    e.interval = .milliseconds(10)
    await e.act(.remove)
    #expect(e.source.memory?.on == false && e.source.removing && e.source.memory?.canFeedNow == false)
    await e.act(.remove)
    #expect(e.failure == "A removal is already under way")
    let follow = Task { await e.follow() }
    for _ in 0..<200 where e.source.busy { try await Task.sleep(for: .milliseconds(10)) }
    follow.cancel()
    #expect(e.source.actions[.remove]?.state == .done && e.source.episodes == 0 && !e.source.offersRemove)

    // other: one namespace at a time.
    let o = MemorySourceEditor(source: try #require(l["other"]), backend: d)
    o.interval = .milliseconds(10)
    await o.act(.remove, namespaces: ["scratch"])
    #expect(o.source.actions[.remove]?.state == .queued)
    let f2 = Task { await o.follow() }
    for _ in 0..<200 where o.source.busy { try await Task.sleep(for: .milliseconds(10)) }
    f2.cancel()
    #expect(o.source.namespaces.map(\.ns) == ["import_old"] && o.source.episodes == 6)
    await o.act(.remove, namespaces: ["telegram_123"])
    #expect(o.failure == "Only namespaces outside the named sources can be removed here")
  }

  /// The demo graph's numbers: a Data health card and its sheet say the same.
  @Test func theDemoAgreesWithItsGraph() async throws {
    let (d, l) = try await Self.demo()
    let health = try await d.graphHealth()
    let tg = health.sources.filter { ["telegram", "groups"].contains($0.id) }
    #expect(l["telegram"]?.episodes == tg.reduce(0) { $0 + $1.episodes })
    #expect(l["gmail"]?.episodes == health.sources.first { $0.id == "email" }?.episodes)
    // Every source has its catalog card, which opens its sheet.
    #expect(Set(health.catalog.map(\.id)) == Set(l.sources.map(\.id)).subtracting(["other"]))
    // Telegram's history is not imported in the demo: it is off, not fed.
    #expect(l["telegram"]?.status == "off" && l["telegram"]?.memory?.on == false)
    // Imported, its graph is 8 days behind: the sheet says why, and offers to feed it now.
    await d.showConnectHistory("telegram", "importing")
    let now = try #require(try await d.memorySources()?["telegram"])
    #expect(now.status == "stale" && now.memory?.on == true && now.behind?.fix == .feedNow)
  }

  /// The badge: a source whose feeding he switched off in its sheet is "off", never behind, whatever its graph says.
  @Test func aSourceSwitchedOffIsNeverBehind() throws {
    let health = GraphHealth(totals: [:], sources: [.init(id: "telegram", label: "Telegram chats", status: "stale"),
                                                     .init(id: "groups", label: "Telegram groups", status: "stale"),
                                                     .init(id: "email", label: "Email", status: "stale")])
    #expect(MemoryOverview(memoryImport: nil, connections: nil, health: health).badge == 3)
    var l = try Self.neutral
    l = l.replacing(MemorySourceChange.memory(false).applied(to: try #require(l["telegram"])).with(status: "off"))
    let o = MemoryOverview(memoryImport: nil, connections: nil, health: health, setup: l)
    // With the sources list, its states decide (one source of truth), never data health's own "stale".
    #expect(!o.attention.contains(.stale(source: "telegram")))
    #expect(o.attention == l.sources.filter(\.state.needsLook).map { .stale(source: $0.id) })
  }
}

private extension MemorySource {
  func with(status: String) -> MemorySource { var s = self; s.status = status; return s }
}

// MARK: offline

/// The demo server behind a switch: off, nothing reaches it (as with no network).
final class Flaky: SectionsBackend, @unchecked Sendable {
  let demo = DemoBackend(wordDelay: 0)
  private let lock = NSLock()
  private var up = true
  private(set) var sent: [String] = []
  var online: Bool {
    get { lock.withLock { up } }
    set { lock.withLock { up = newValue } }
  }
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    guard online else { throw GatewayError(status: 0, message: "The Internet connection appears to be offline.") }
    if method != "GET" { lock.withLock { sent.append("\(method) \(path)") } }
    return try await demo.sectionsData(method, path, query: query, body: body)
  }
}

/// The owner: "all apps must be fast and work offline with cache". The last answer is kept on this Mac and drawn at
/// once; a change made offline is drawn as made, marked as not sent, and sent when the server answers again; Back Up
/// Now and Feed Now wait the same way; Remove never waits.
@MainActor @Suite struct MemorySourcesOfflineTests {
  static func file() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("memory-sources-\(UUID().uuidString).json") }

  @Test func theLastAnswerIsKeptAndOpensOffline() async throws {
    let url = Self.file()
    defer { try? FileManager.default.removeItem(at: url) }
    let b = Flaky()
    let t0 = Date(timeIntervalSince1970: 1_795_600_000)
    let cache = MemorySourceCache(url: url)
    cache.use(account: "a1")
    await cache.refresh(b, now: t0)
    #expect(cache.list?.sources.count == 11 && !cache.offline && cache.savedAt == t0)
    #expect(!cache.dated(now: t0.addingTimeInterval(60)) && cache.dated(now: t0.addingTimeInterval(MemorySourceCache.fresh + 1)))

    // A new launch, offline: everything is there at once, said to be from then.
    b.online = false
    let again = MemorySourceCache(url: url)
    again.use(account: "a1")
    #expect(again.list == cache.list && again.savedAt == t0)
    await again.refresh(b, now: t0.addingTimeInterval(30))
    #expect(again.offline && again.dated() && again.list?["gmail"] != nil && again.savedAt == t0)
    // Another account's sources are never shown.
    let other = MemorySourceCache(url: url)
    other.use(account: "b2")
    #expect(other.list == nil && other.pending.isEmpty)
  }

  @Test func changesMadeOfflineWaitAndAreSentInOrder() async throws {
    let url = Self.file()
    defer { try? FileManager.default.removeItem(at: url) }
    let b = Flaky()
    let cache = MemorySourceCache(url: url)
    cache.use(account: "a1")
    await cache.refresh(b)
    let gmail = try #require(cache.list?["gmail"])
    b.online = false
    let e = MemorySourceEditor(source: gmail, backend: b, cache: cache)
    await e.set(.priority(.low))
    await e.set(.priority(.high))
    await e.set(.memory(false))
    await e.act(.feedNow)
    // Drawn as made, marked as waiting, no failure; the newest of each setting only.
    #expect(e.failure == nil && e.source.memory?.priority == .high && e.source.memory?.on == false)
    #expect(e.isPending(.priority) && e.isPending(.memory) && e.isPending(.feedNow) && !e.isPending(.backup))
    #expect(cache.pending.map(\.kind) == [.priority, .memory, .feedNow] && cache.list?["gmail"]?.status == "off")
    #expect(b.sent.isEmpty)
    // Kept across a launch.
    let relaunched = MemorySourceCache(url: url)
    relaunched.use(account: "a1")
    #expect(relaunched.pending == cache.pending)

    // Back online: sent oldest first; the server's answer replaces what was drawn.
    b.online = true
    await cache.flush(b)
    #expect(cache.pending.isEmpty && !cache.offline)
    #expect(b.sent == ["PUT api/v1/memory/sources/gmail", "PUT api/v1/memory/sources/gmail", "POST api/v1/memory/sources/gmail/feed-now"])
    // Feed Now was refused (feeding was off by then): dropped, and its words kept for the sheet.
    #expect(cache.refused["gmail"] == "Feeding into memory is off: turn it on first")
    #expect(cache.server?["gmail"]?.memory?.priority == .high && cache.server?["gmail"]?.memory?.on == false)
  }

  @Test func removeNeverWaits() async throws {
    let b = Flaky()
    let cache = MemorySourceCache(url: nil)
    cache.use(account: "a1")
    await cache.refresh(b)
    b.online = false
    let e = MemorySourceEditor(source: try #require(cache.list?["telegram"]), backend: b, cache: cache)
    await e.act(.remove)
    #expect(e.failure == "Removing needs a connection to your server." && cache.pending.isEmpty)
    await e.act(.backupNow)
    #expect(e.offline && e.isPending(.backupNow) && MemorySourcePending(source: "telegram", action: .remove) == nil)
    await e.act(.remove)
    #expect(e.failure == "Removing needs a connection to your server." && cache.pending.count == 1)
  }

  /// The sheet tries again while it is open: what waits goes as soon as the server answers.
  @Test func theSheetSendsWhatWaitsWhenTheServerIsBack() async throws {
    let b = Flaky()
    let cache = MemorySourceCache(url: nil)
    cache.use(account: "a1")
    await cache.refresh(b)
    b.online = false
    let e = MemorySourceEditor(source: try #require(cache.list?["telegram"]), backend: b, cache: cache)
    e.interval = .milliseconds(10)
    await e.set(.since("2019-03-01"))
    #expect(e.isPending(.since))
    let follow = Task { await e.follow() }
    try await Task.sleep(for: .milliseconds(50))
    #expect(e.isPending(.since))
    b.online = true
    for _ in 0..<200 where e.isPending(.since) { try await Task.sleep(for: .milliseconds(10)) }
    follow.cancel()
    #expect(!e.isPending(.since) && !e.offline && cache.server?["telegram"]?.memory?.since == "2019-03-01")
  }
}
