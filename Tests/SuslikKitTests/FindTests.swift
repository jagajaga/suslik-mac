import Foundation
import Testing
@testable import SuslikKit

// feature: search.universal
@Suite struct SuslikLinkTests {
  func l(_ s: String) -> SuslikLink? { SuslikLink(string: s) }

  @Test func everyLinkTheSearchHandsOut() {
    #expect(l("suslik://chat/42") == .chat(42))
    #expect(l("suslik://chat/42?message=7") == .chat(42, message: 7))
    #expect(l("suslik://chat/42?message=0") == .chat(42))
    #expect(l("suslik://chat/42?message=x") == .chat(42))
    #expect(l("suslik://chat/new") == .newChat)
    #expect(l("suslik://chat/abc") == nil)
    #expect(l("suslik://chat/-3") == nil)
    #expect(l("suslik://meeting/rec_kickoff") == .meeting("rec_kickoff"))
    #expect(l("suslik://meeting/rec%201?t=95") == .meeting("rec 1", t: 95))
    #expect(l("suslik://meeting/rec?t=12.5") == .meeting("rec", t: 12.5))
    #expect(l("suslik://meeting/rec?t=-1") == .meeting("rec"))
    #expect(l("suslik://person/p_marcus") == .person("p_marcus"))
    #expect(l("suslik://note/Projects/Spring%20Offsite.md") == .note("Projects/Spring Offsite.md"))
    #expect(l("suslik://note/People/%D0%93%D1%80%D0%B8%D1%88%D0%B0.md") == .note("People/Гриша.md"))
    // Changed deliberately (workspace links): ".." is the server's to refuse or normalise, not the app's.
    #expect(l("suslik://note/../etc/passwd") == .note("../etc/passwd"))
    #expect(l("suslik://workspace/research/r.md") == .workspace("research/r.md"))
    #expect(l("suslik://file/f_123") == .file("f_123"))
    #expect(l("suslik://inbox/n1") == .inbox("n1"))
    #expect(l("suslik://inbox") == .inbox(nil))
    #expect(l("suslik://folder/3") == .folder(3))
    #expect(l("suslik://folder/new") == .newFolder)
    #expect(l("suslik://folder/x") == nil)
    #expect(l("suslik://meetings") == .meetings)
    #expect(l("suslik://people") == .people)
    #expect(l("suslik://notes") == .notes)
    #expect(l("suslik://files") == .files)
    #expect(l("suslik://chats") == .chats)
    #expect(l("suslik://settings") == .settings(nil))
    #expect(l("suslik://settings/notifications") == .settings("notifications"))
    #expect(l("SUSLIK://Meetings") == .meetings)
    #expect(l("suslik://skill/x1?at=5") == .skill(name: "x1", at: 5))
    #expect(l("suslik://nowhere/1") == nil)
    #expect(l("https://example.com/chat/1") == nil)
  }

  @Test func whereEachOneOpens() {
    #expect(SuslikLink.chat(42).showTarget == "open:42")
    #expect(SuslikLink.chat(42, message: 7).showTarget == "open:42:7")
    #expect(SuslikLink.meeting("rec").showTarget == "meeting:rec")
    #expect(SuslikLink.meeting("rec", t: 95.7).showTarget == "meeting:rec:at:95")
    #expect(SuslikLink.file("f1").showTarget == "file:f1")
    #expect(SuslikLink.folder(3).showTarget == "folder:3")
    #expect(SuslikLink.newChat.showTarget == "new-chat")
    #expect(SuslikLink.newFolder.showTarget == "new-folder")
    #expect(SuslikLink.settings("devices").showTarget == "settings:devices")
    #expect(SuslikLink.people.showTarget == "people")
    #expect(SuslikLink.inbox("n1").showTarget == "inbox:n1")
  }
}

@Suite struct FindParsingTests {
  static let json = """
  { "query": { "text": "fundation from:greg", "terms": ["fundation"],
               "expansions": [{ "term": "fundation", "forms": [{ "word": "foundation", "why": "typo" }] }],
               "filters": { "chips": [{ "kind": "person", "value": "greg", "raw": "from:greg" }] } },
    "groups": [
      { "type": "meeting", "title": "Meetings", "total": 7, "more": true, "cursor": "eyJvIjo1fQ",
        "items": [{ "type": "meeting", "kind": "meeting", "ref": "meeting:r1", "title": "Meeting 1 foundation", "subtitle": "Greg",
                    "snippet": "Summary: the Foundation", "highlights": [[13, 23]], "titleHighlights": [[8, 18]], "why": ["typo", "title"],
                    "deepLink": "suslik://meeting/r1", "at": 1763300000, "score": 2.5, "meetingId": "r1",
                    "moment": { "t": 754, "snippet": "the foundation board", "highlights": [[4, 14]] } },
                  { "type": "meeting", "kind": "line", "ref": "line:r2:3", "title": "Old", "snippet": "x", "deepLink": "suslik://meeting/r2?t=30",
                    "meetingId": "r2", "t": 30 }] }],
    "topHit": { "type": "meeting", "kind": "meeting", "ref": "meeting:r1", "title": "Meeting 1 foundation", "deepLink": "suslik://meeting/r1" },
    "tookMs": 3.2 }
  """

  @Test func theGatewaysAnswer() throws {
    let r = FindResults.parse(try J.parse(Data(Self.json.utf8)))
    #expect(r.chips == [FindChip(kind: "person", value: "greg", raw: "from:greg")])
    #expect(r.groups.count == 1)
    let g = r.groups[0]
    #expect(g.total == 7 && g.more && g.cursor == "eyJvIjo1fQ")
    let m = g.items[0]
    #expect(m.highlights == [13..<23] && m.titleHighlights == [8..<18])
    #expect(m.at == Date(timeIntervalSince1970: 1763300000))
    #expect(m.moment == FindMoment(t: 754, snippet: "the foundation board", highlights: [4..<14]))
    #expect(m.link == .meeting("r1"))
    #expect(m.momentLink == .meeting("r1", t: 754))
    let old = g.items[1]
    #expect(old.isLine && old.link == .meeting("r2", t: 30) && old.momentLink == nil)
    #expect(r.topHit?.ref == "meeting:r1")
    let hint = try #require(r.hint(for: m))
    #expect(hint.why == "typo" && hint.from == "fundation" && hint.to == "foundation")
    #expect(r.hint(for: old) == nil)
  }

  @Test func spansCountUTF16LikeTheServer() {
    let s = "😀 Гриша and Greg"
    // JavaScript: "😀" is two code units; "Гриша" starts at 3.
    let r = FindText.ranges([3..<8, 13..<17, 40..<50], in: s)
    #expect(r.map { String(s[$0]) } == ["Гриша", "Greg"])
    // Half an emoji widens to the whole of it.
    #expect(FindText.ranges([1..<2], in: s).map { String(s[$0]) } == ["😀"])
  }

  @Test func chipsComeOutOfTheQuery() {
    #expect(FindText.removing(FindChip(kind: "person", value: "greg", raw: "from:greg"), from: "from:greg sample plan") == "sample plan")
    #expect(FindText.removing(FindChip(kind: "folder", value: "Folder 3", raw: "in:\"Folder 3\""),
                              from: "budget in:\"Folder 3\" -draft") == "budget -draft")
    #expect(FindText.clock(754) == "12:34" && FindText.clock(3723) == "1:02:03")
  }
}

/// The demo's search answers like the gateway does (so --demo and the UI tests have real results).
@Suite struct DemoFindTests {
  /// The OS's US and Russian layouts, enabled on this Mac or not: the wrong-layout results do not depend on its settings.
  static let usRussian = KeyboardLayouts(ids: ["com.apple.keylayout.US", "com.apple.keylayout.Russian"])
  let demo = DemoBackend(wordDelay: 0, keyboard: DemoFindTests.usRussian)

  @Test func aWordTypedInTheWrongLayoutReadsBackThroughTheOSLayouts() {
    let layouts = DemoFindTests.usRussian
    #expect(layouts.swaps("ghbdtn") == ["привет"] && layouts.swaps("руддщ") == ["hello"])
    // The keys right of P and L, and Shift: what the layouts type there, not a table of ours.
    #expect(layouts.swaps("[jhjij") == ["хорошо"] && layouts.swaps("ж") == [";"])
    #expect(layouts.swaps("Ghbdtn") == ["привет"])
    // A word mixing two layouts was not typed in either of them.
    #expect(layouts.swaps("gпривет").isEmpty)
    // One layout: nothing to swap into. Any pair of layouts works, e.g. the German one swaps Y and Z.
    #expect(KeyboardLayouts(ids: ["com.apple.keylayout.US"]).swaps("ghbdtn").isEmpty)
    #expect(KeyboardLayouts(ids: ["com.apple.keylayout.US", "com.apple.keylayout.German"]).swaps("zes") == ["yes"])
  }

  /// The layouts are data read once from the OS (scripts/keyboard-layouts.swift), never Text Input Sources at run
  /// time: its session service at times never answered on the Mac builder, and the test process hung on it for good.
  @Test func theLayoutsAreDataNotAQuestionToTheOS() throws {
    for (id, slots) in KeyboardLayouts.data { #expect(slots.count == 256, "\(id): \(slots.count) slots") }
    #expect(KeyboardLayouts.demo.swaps("ghbdtn") == ["привет"])
    let here = URL(fileURLWithPath: #filePath)
    // SuslikKit (the demo's search, everything the tests run); the app's hotkey label reads the current layout itself.
    let kit = here.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/SuslikKit")
    let files = FileManager.default.enumerator(at: kit, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
    #expect(!files.isEmpty)
    for f in files {
      let text = try String(contentsOf: f, encoding: .utf8)
      #expect(!text.contains("TISCreateInputSourceList") && !text.contains("TISCopyCurrent"), "\(f.lastPathComponent) asks Text Input Sources at run time")
    }
  }

  @Test func withOneLayoutNoQueryIsReadAsTheWrongLayout() async throws {
    let us = DemoBackend(wordDelay: 0, keyboard: KeyboardLayouts(ids: ["com.apple.keylayout.US"]))
    let r = try await us.find("vfhrec")
    #expect(!r.groups.flatMap(\.items).contains { $0.why.contains("layout") })
  }

  @Test func typosLayoutsAndOtherScripts() async throws {
    let typo = try await demo.find("fundation")
    let kickoff = try #require(typo.groups.flatMap(\.items).first { $0.ref == "meeting:rec_kickoff" })
    #expect(kickoff.why.contains("typo"))
    #expect(typo.hint(for: kickoff)?.to == "foundation")
    // "маркус" typed on an English keyboard.
    let layout = try await demo.find("vfhrec")
    #expect(layout.topHit?.ref == "person:p_marcus")
    let translit = try await demo.find("fairweather")
    #expect(translit.groups.first?.type == "person")
    let cyr = try await demo.find("Фэрвезер")
    #expect(cyr.topHit?.ref == "person:p_marcus")
    // Unicode's transliteration, either way of spelling Cyrillic in Latin.
    let latin = try await demo.find("fervezer")  // Фэрвезер
    #expect(latin.topHit?.ref == "person:p_marcus" && latin.topHit?.why.contains("translit") == true)
    let golvik = try await demo.find("голвик")
    #expect(golvik.groups.first { $0.type == "note" }?.items.first?.why.contains("translit") == true)
    #expect(DemoFind.sameSpelling("zhenya", "женя", last: true) && DemoFind.sameSpelling("elena", "елена", last: true))
    #expect(!DemoFind.sameSpelling("olga", "olga", last: true) && !DemoFind.sameSpelling("ol", "ольга", last: true))
  }

  @Test func anActionIsFoundByItsNameNotBySynonyms() async throws {
    #expect(try await demo.find("Новый чат").topHit?.ref == "action:new-chat")
    #expect(try await demo.find("настройки").topHit?.ref == "action:settings")
    #expect(try await demo.find("obsidian").groups.allSatisfy { $0.type != "action" })
  }

  @Test func aMeetingWithTheMomentInItsTranscript() async throws {
    let r = try await demo.find("semester")
    let m = try #require(r.groups.first { $0.type == "meeting" }?.items.first)
    #expect(m.ref == "meeting:rec_coffee")
    let moment = try #require(m.moment)
    #expect(moment.snippet.contains("semester") && !moment.highlights.isEmpty)
    #expect(m.momentLink == .meeting("rec_coffee", t: moment.t))
  }

  @Test func filtersBecomeChipsAndPagesFollowTheCursor() async throws {
    let r = try await demo.find("type:meeting from:jan")
    #expect(r.chips.map(\.kind) == ["type", "person"])
    #expect(r.groups.map(\.type) == ["meeting"])
    #expect(Set(r.groups[0].items.map(\.ref)) == ["meeting:rec_coffee", "meeting:rec_kickoff"])
    let first = try await demo.find("the", types: ["message"], limit: 2)
    let g = try #require(first.groups.first)
    #expect(g.items.count == 2 && g.more && g.cursor != nil)
    let next = try await demo.find("the", types: ["message"], limit: 2, cursor: g.cursor)
    #expect(Set(next.groups[0].items.map(\.ref)).isDisjoint(with: g.items.map(\.ref)))
    let actions = try await demo.find("new chat")
    #expect(actions.topHit?.link == .newChat)
    try await demo.findOpened(ref: "note:Travel/Golvik.md")
  }
}

/// The ⌘K palette's state.
@MainActor @Suite struct SearchPaletteModelTests {
  actor Calls {
    var list: [(q: String, types: [String], limit: Int?, cursor: String?)] = []
    func add(_ q: String, _ t: [String], _ l: Int?, _ c: String?) { list.append((q, t, l, c)) }
  }

  nonisolated static func item(_ type: String, _ n: Int) -> FindItem {
    FindItem(type: type, ref: "\(type):\(n)", title: "\(type) \(n)", deepLink: "suslik://chats")
  }

  nonisolated static func answer(_ q: String) -> FindResults {
    FindResults(text: q, groups: [
      FindGroup(type: "person", title: "People", total: 2, items: [item("person", 1), item("person", 2)]),
      FindGroup(type: "message", title: "Messages", total: 9, more: true, cursor: "c5", items: (1...5).map { item("message", $0) }),
    ], topHit: item("person", 1))
  }

  func model(_ calls: Calls, delay: @escaping @Sendable (String) -> UInt64 = { _ in 0 }) -> SearchPaletteModel {
    let m = SearchPaletteModel(search: { q, types, limit, cursor in
      await calls.add(q, types, limit, cursor)
      // Not cancellable: a request already out answers late anyway.
      let wait = delay(q)
      if wait > 0 { await withCheckedContinuation { c in DispatchQueue.global().asyncAfter(deadline: .now() + .nanoseconds(Int(wait))) { c.resume() } } }
      if cursor != nil {
        return FindResults(text: q, groups: [FindGroup(type: types[0], title: "", total: 9, more: false, cursor: nil,
                                                       items: (6...9).map { Self.item(types[0], $0) } + [Self.item(types[0], 5)])])
      }
      return Self.answer(q)
    })
    m.debounce = 30_000_000
    return m
  }

  /// A gate tasks wait at until the test opens it (no wall clock: a hosted runner may take 50 ms over a 5 ms sleep).
  actor Gate {
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var opened = false
    func wait() async {
      if opened { return }
      await withCheckedContinuation { waiting.append($0) }
    }
    func open() {
      opened = true
      for w in waiting { w.resume() }
      waiting = []
    }
  }

  @Test func typingFastAsksOnceForTheLastText() async throws {
    let calls = Calls()
    // The pause after a keystroke lasts until the test ends it: every letter is typed within it, however slow the runner.
    let pause = Gate()
    let m = SearchPaletteModel(search: { q, types, limit, cursor in
      await calls.add(q, types, limit, cursor)
      return Self.answer(q)
    }, sleep: { _ in await pause.wait(); try Task.checkCancellation() })
    for q in ["f", "fu", "fun", "fund"] { m.query = q; await Task.yield() }
    #expect(m.loading)
    await pause.open()
    await m.settleAll()
    #expect(await calls.list.map(\.q) == ["fund"])
    #expect(m.results?.text == "fund" && !m.loading)
  }

  @Test func aLateAnswerToOldTextIsDropped() async throws {
    let calls = Calls()
    let gate = Gate()
    let m = SearchPaletteModel(search: { q, types, limit, cursor in
      await calls.add(q, types, limit, cursor)
      // Not cancellable: a request already out answers late anyway.
      if q == "slow" { await gate.wait() }
      return Self.answer(q)
    }, sleep: { _ in })
    m.query = "slow"
    // Its request is out (however long the runner takes to get there).
    while await calls.list.isEmpty { await Task.yield() }
    m.query = "fast"
    await m.settle()
    #expect(m.results?.text == "fast" && m.answered == "fast")
    // The slow one answers now, after the fast one: dropped.
    await gate.open()
    await m.settleAll()
    #expect(await calls.list.map(\.q) == ["slow", "fast"])
    #expect(m.results?.text == "fast" && m.answered == "fast")
    m.query = ""
    #expect(m.results == nil && m.rows.isEmpty && !m.loading)
  }

  @Test func arrowsSkipHeadersAndStopAtTheEnds() async {
    let m = model(Calls())
    m.query = "p"
    await m.settle()
    // Top hit, then People (its other person: the top hit is not listed twice), then Messages and its "Show all".
    #expect(m.rows.map(\.id) == ["top|person:1", "header|person", "item|person|person:2", "header|message"]
              + (1...5).map { "item|message|message:\($0)" } + ["more|message"])
    #expect(m.selected == "top|person:1")
    m.move(-1)
    #expect(m.selected == "top|person:1")
    m.move(1)
    #expect(m.selected == "item|person|person:2")
    m.move(1)
    #expect(m.selected == "item|message|message:1")
    m.move(100)
    #expect(m.selected == "more|message")
    #expect(m.activate() == .loadMore("message"))
    m.jump(toGroup: 1)
    #expect(m.selected == "item|person|person:2")
    m.jump(toGroup: 2)
    #expect(m.selected == "item|message|message:1")
    m.jump(toGroup: 7)
    #expect(m.selected == "item|message|message:1")
    #expect(m.activate() == .open(Self.item("message", 1)))
  }

  @Test func showAllPagesThatGroupWithItsCursor() async {
    let calls = Calls()
    let m = model(calls)
    m.query = "p"
    await m.settle()
    await m.loadMore("message")
    let last = await calls.list.last
    #expect(last?.q == "p" && last?.types == ["message"] && last?.cursor == "c5" && last?.limit == 20)
    let messages = m.groups.first { $0.type == "message" }
    #expect(messages?.items.map(\.ref) == (1...9).map { "message:\($0)" })
    #expect(messages?.more == false)
    #expect(!m.rows.contains { $0.id == "more|message" })
    // A new query starts from its own first page.
    m.query = "pp"
    await m.settle()
    #expect(m.groups.first { $0.type == "message" }?.items.count == 5)
  }

  @Test func chipsAreRemovable() async {
    let m = SearchPaletteModel(search: { q, _, _, _ in
      FindResults(text: q, chips: q.contains("from:jan") ? [FindChip(kind: "person", value: "jan", raw: "from:jan")] : [])
    })
    m.debounce = 0
    m.query = "from:jan sample"
    await m.settle()
    #expect(m.chips.count == 1)
    m.remove(m.chips[0])
    #expect(m.query == "sample")
    await m.settle()
    #expect(m.chips.isEmpty)
  }

  final class Memory: FindHistoryStore, @unchecked Sendable {
    var saved: ([String], [FindItem]) = ([], [])
    func load() -> (queries: [String], items: [FindItem]) { saved }
    func save(queries: [String], items: [FindItem]) { saved = (queries, items) }
  }

  @Test func recentSearchesAndOpenedResultsWhenEmpty() async {
    let history = Memory()
    let opened = Calls()
    let m = SearchPaletteModel(search: { q, _, _, _ in Self.answer(q) }, opened: { ref in await opened.add(ref, [], nil, nil) }, history: history)
    m.debounce = 0
    m.query = "sample"
    await m.settle()
    var hit = Self.item("person", 1)
    hit.highlights = [0..<3]
    m.opened(hit)
    m.query = ""
    #expect(m.rows.map(\.id) == ["recent|sample", "opened|person:1"])
    #expect(m.rows.last?.item?.highlights == [])
    #expect(m.selected == "recent|sample")
    #expect(m.activate() == .search("sample"))
    #expect(m.query == "sample")
    // The server is told in a task of its own: waited for until it has run (a fixed 50 ms was too short on a hosted runner).
    await until("the server told") { await !opened.list.isEmpty }
    #expect(await opened.list.map(\.q) == ["person:1"])
    // Kept between launches.
    let again = SearchPaletteModel(search: { q, _, _, _ in Self.answer(q) }, history: history)
    #expect(again.recentQueries == ["sample"] && again.recentItems.map(\.ref) == ["person:1"])
    again.clearHistory()
    #expect(history.saved.0.isEmpty && again.rows.isEmpty)
  }

  @Test func nothingFound() async {
    let m = SearchPaletteModel(search: { q, _, _, _ in FindResults(text: q) })
    m.debounce = 0
    m.query = "zzz"
    await m.settle()
    #expect(m.nothingFound)
  }
}

/// The toolbar field's search in the middle column (FindPresentation.list): the chats here first and at once, the server's
/// groups in a fixed order, the last answer kept up while the next comes, nothing picked until he goes down into the
/// list, and the keyboard between the field and the results.
@MainActor @Suite struct SearchListModelTests {
  typealias P = SearchPaletteModelTests

  nonisolated static func item(_ type: String, _ n: Int, chat: Int64? = nil) -> FindItem {
    var i = FindItem(type: type, ref: "\(type):\(n)", title: "\(type) \(n)", deepLink: "suslik://chats")
    i.chatId = chat
    return i
  }

  /// The server's groups best first, as the gateway sends them: people, an action, chats (one also here), messages
  /// (one in the folder), meetings, a folder.
  nonisolated static func answer(_ q: String) -> FindResults {
    FindResults(text: q, groups: [
      FindGroup(type: "person", title: "People", total: 1, items: [item("person", 1)]),
      FindGroup(type: "action", title: "Actions", total: 1, items: [item("action", 1)]),
      FindGroup(type: "chat", title: "Chats", total: 2, items: [FindItem(type: "chat", ref: "chat:7", title: "Seven"), item("chat", 9, chat: 9)].map {
        var i = $0; if i.ref == "chat:7" { i.chatId = 7 }; return i
      }),
      FindGroup(type: "message", title: "Messages", total: 9, more: true, cursor: "c3",
                items: [item("message", 1, chat: 9), item("message", 2, chat: 3), item("message", 3, chat: 9)]),
      FindGroup(type: "folder", title: "Folders", total: 1, items: [item("folder", 1)]),
      FindGroup(type: "meeting", title: "Meetings", total: 1, items: [item("meeting", 1)]),
    ], topHit: item("person", 1))
  }

  static func local(_ q: String) -> [FindItem] {
    LocalChatFind.items([Chat(id: 7, title: "Seven seas"), Chat(id: 3, title: "Seventh heaven"), Chat(id: 5, title: "Other")], query: q)
  }

  func model(gate: P.Gate? = nil, calls: P.Calls = P.Calls()) -> SearchPaletteModel {
    let m = SearchPaletteModel(search: { q, types, limit, cursor in
      await calls.add(q, types, limit, cursor)
      if let gate { await gate.wait() }
      return Self.answer(q)
    }, presentation: .list, sleep: { _ in })
    m.localChats = Self.local
    return m
  }

  @Test func theListWaitsAMomentAndAsksOnceForTheLastText() async {
    let calls = P.Calls()
    let pause = P.Gate()
    let m = SearchPaletteModel(search: { q, types, limit, cursor in
      await calls.add(q, types, limit, cursor)
      return Self.answer(q)
    }, presentation: .list, sleep: { ns in
      #expect(ns == 150_000_000)
      await pause.wait(); try Task.checkCancellation()
    })
    #expect(m.debounce == 150_000_000)
    for q in ["s", "se", "sev"] { m.query = q; await Task.yield() }
    await pause.open()
    await m.settleAll()
    #expect(await calls.list.map(\.q) == ["sev"])
  }

  @Test func chatsHereComeFirstAndAtOnce() async {
    let gate = P.Gate()
    let m = model(gate: gate)
    m.query = "seve"
    // Before the server answers: the chats here whose titles match, in the list's order, the match marked.
    #expect(m.rows.map(\.id) == ["header|chat", "item|chat|chat:7", "item|chat|chat:3"])
    #expect(m.rows[1].item?.titleHighlights == [0..<4])
    #expect(m.loading && !m.nothingFound)
    await gate.open()
    await m.settle()
    // Then the server's: its other chat after ours (chat 7 is not listed twice), each group in the list's order, no top
    // hit, no actions.
    #expect(m.rows.map(\.id) == [
      "header|chat", "item|chat|chat:7", "item|chat|chat:3", "item|chat|chat:9",
      "header|message", "item|message|message:1", "item|message|message:2", "item|message|message:3", "more|message",
      "header|meeting", "item|meeting|meeting:1",
      "header|person", "item|person|person:1",
      "header|folder", "item|folder|folder:1",
    ])
    if case .header(let g) = m.rows[0] { #expect(g.total == 3) }
  }

  @Test func theLastAnswerStaysUpUntilTheNextAndALateOneIsDropped() async {
    let calls = P.Calls()
    let gate = P.Gate()
    let m = SearchPaletteModel(search: { q, types, limit, cursor in
      await calls.add(q, types, limit, cursor)
      if q == "seven" { await gate.wait() }
      return Self.answer(q)
    }, presentation: .list, sleep: { _ in })
    m.localChats = Self.local
    m.query = "sev"
    await m.settle()
    #expect(m.answered == "sev")
    m.query = "seven"
    while await calls.list.count < 2 { await Task.yield() }
    // Typing on: the groups of "sev" stay (no flicker), while "seven" is asked.
    #expect(m.loading && m.rows.contains { $0.id == "header|meeting" })
    m.query = "seventh"
    await m.settle()
    #expect(m.answered == "seventh" && m.results?.text == "seventh")
    // "seven" answers last: dropped.
    await gate.open()
    await m.settleAll()
    #expect(m.answered == "seventh" && m.results?.text == "seventh" && !m.loading)
    #expect(m.rows.filter { if case .item(group: "chat", _) = $0 { true } else { false } }.map(\.item?.ref) == ["chat:3", "chat:7", "chat:9"])
    m.query = ""
    #expect(m.rows.isEmpty && m.results == nil && m.selected == nil)
  }

  @Test func inAFolderItsChatsAndMessagesComeFirst() async {
    let m = model()
    m.scope = [3, 9]
    m.query = "seve"
    await m.settle()
    let refs = m.rows.compactMap(\.item?.ref)
    #expect(Array(refs.prefix(3)) == ["chat:3", "chat:9", "chat:7"])
    #expect(refs.filter { $0.hasPrefix("message:") } == ["message:1", "message:2", "message:3"])
    m.scope = [3]
    #expect(m.rows.compactMap(\.item?.ref).filter { $0.hasPrefix("message:") } == ["message:2", "message:1", "message:3"])
  }

  @Test func nothingIsPickedUntilHeGoesDownIntoTheList() async {
    let m = model()
    m.query = "seve"
    await m.settle()
    #expect(m.selected == nil && !m.inResults)
    // In the field: ↑ and esc on an empty field are the field's.
    #expect(m.key(.up) == .ignored)
    // ↓: into the results, at the first row.
    #expect(m.key(.down) == .focusResults)
    #expect(m.inResults && m.selected == "item|chat|chat:7")
    // ↑ on the first row: back up to the field.
    #expect(m.key(.up) == .focusField)
    #expect(!m.inResults)
    #expect(m.key(.down) == .focusResults)
    #expect(m.key(.down) == .handled && m.selected == "item|chat|chat:3")
    #expect(m.key(.down) == .handled && m.key(.down) == .handled)
    // Headers are skipped.
    #expect(m.selected == "item|message|message:1")
    #expect(m.key(.up) == .handled && m.selected == "item|chat|chat:9")
    // ⏎ opens the row.
    #expect(m.key(.enter) == .act(.open(m.rows.first { $0.id == "item|chat|chat:9" }!.item!)))
    // "Show all" pages its group.
    m.pick("more|message")
    #expect(m.inResults && m.key(.enter) == .act(.loadMore("message")))
    // A header cannot be picked.
    m.pick("header|person")
    #expect(m.selected == "more|message")
    // Typing again: the keys are the field's, the pick stays while its row does.
    m.query = "seven"
    #expect(!m.inResults && m.selected == "more|message")
    await m.settle()
    // esc in the results: the search is cleared, back to the field (and the normal list).
    #expect(m.key(.down) == .focusResults)
    #expect(m.key(.escape) == .focusField)
    #expect(m.query.isEmpty && m.rows.isEmpty && m.selected == nil && !m.inResults)
    #expect(m.key(.escape) == .ignored)
    // esc in the field with text: cleared, the field keeps the keys.
    m.query = "x"
    #expect(m.key(.escape) == .handled && m.query.isEmpty)
    // ⏎ in the field goes down into the results like ↓ (it does not open what he has not seen picked).
    m.query = "seve"
    await m.settle()
    #expect(m.key(.enter) == .focusResults && m.selected == "item|chat|chat:7")
  }

  @Test func nothingFoundAndNoKeys() async {
    let m = SearchPaletteModel(search: { q, _, _, _ in FindResults(text: q) }, presentation: .list, sleep: { _ in })
    m.query = "zzz"
    await m.settle()
    #expect(m.nothingFound && m.rows.isEmpty)
    #expect(m.key(.down) == .ignored && !m.inResults)
  }

  @Test func theDemoAnswersTheList() async {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await s.refresh()
    let m = SearchPaletteModel(backend: s.backend, history: nil, presentation: .list)
    m.debounce = 0
    m.localChats = { q in LocalChatFind.items(s.chats + s.archived, query: q) }
    m.query = "sample"
    #expect(m.rows.compactMap(\.item?.ref) == ["chat:110"])
    await m.settle()
    let groups = m.rows.compactMap { r -> String? in if case .header(let g) = r { g.type } else { nil } }
    #expect(groups.first == "chat" && groups.contains("message") && groups.contains("meeting") && !groups.contains("action"))
    #expect(groups == SearchPaletteModel.listOrder.filter(groups.contains))
    // The owner's own words: a chat here by its title, at once.
    m.query = "vexley"
    #expect(m.rows.compactMap(\.item?.ref).first == "chat:111")
  }
}

@Suite struct LocalChatFindTests {
  let chats = [Chat(id: 1, title: "Open items, foundation draft"), Chat(id: 2, title: "Ёлка и пятница"), Chat(id: 3, title: "Café 🧠 notes"),
               Chat(id: 4, title: "Open jobs")]

  func ids(_ q: String) -> [Int64] { LocalChatFind.items(chats, query: q).compactMap(\.chatId) }

  @Test func everyWordInTheTitleAnyCaseOrAccent() {
    #expect(ids("open") == [1, 4])
    #expect(ids("OPEN found") == [1])
    #expect(ids("елка") == [2])
    #expect(ids("cafe") == [3])
    #expect(ids("open -jobs") == [1])
    #expect(ids("\"foundation draft\"") == [1])
    #expect(ids("vexley open email").isEmpty)
    #expect(ids("   ").isEmpty)
  }

  @Test func filtersAreTheServers() {
    #expect(ids("from:greg open").isEmpty)
    #expect(ids("in:\"Folder 2\" open").isEmpty)
    #expect(ids("type:meeting open").isEmpty)
    #expect(ids("has:file open").isEmpty)
    #expect(ids("2026-10 open").isEmpty)
    #expect(ids("type:chat open") == [1, 4])
  }

  @Test func matchesAreMarkedInUTF16LikeTheServer() {
    let i = LocalChatFind.items(chats, query: "notes")[0]
    // "Café 🧠 " is 8 UTF-16 units (the brain is two).
    #expect(i.titleHighlights == [8..<13])
    #expect(i.ref == "chat:3" && i.deepLink == "suslik://chat/3" && i.link == .chat(3))
    #expect(LocalChatFind.items(chats, query: "op en")[0].titleHighlights == [0..<4])
  }
}
