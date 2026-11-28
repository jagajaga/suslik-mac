import Foundation
import Testing
@testable import SuslikKit

// feature: files.sort_search
/// Files' sort, filters, search and date groups (FilesQuery, FileGroups, FilesModel): what the owner sees in which order.
@MainActor @Suite struct FilesQueryTests {
  /// Wednesday 2026-11-18 15:00 in Moscow (weeks start on Monday there).
  static let cal: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "Europe/Moscow")!
    c.firstWeekday = 2
    return c
  }()
  static func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 12) -> TimeInterval {
    cal.date(from: DateComponents(year: y, month: m, day: d, hour: h))!.timeIntervalSince1970
  }
  static let now = Date(timeIntervalSince1970: at(2026, 11, 18, 15))

  static func file(_ name: String, mime: String = "application/octet-stream", kind: String = "document", size: Int64 = 100, chat: Int64 = 1,
                   chatTitle: String = "Chat A", date: TimeInterval = at(2026, 11, 18), from: String = "owner", type: String? = nil, id: String? = nil) -> FileItem {
    var f = FileItem(fileId: id ?? name, name: name, mimeType: mime, size: size, kind: kind, chatId: chat, chatTitle: chatTitle,
                     messageId: 1, date: date, from: from)
    f.type = type
    return f
  }

  // MARK: kinds

  @Test func kindsFollowTheGatewaysRuleInItsOrder() {
    func t(_ mime: String, _ kind: String = "document", _ name: String = "x") -> FileType { FileType.of(mime: mime, kind: kind, name: name) }
    #expect(t("image/png") == .image)
    #expect(t("application/octet-stream", "photo") == .image)
    #expect(t("application/octet-stream", "document", "IMG_1.HEIC") == .image)
    #expect(t("video/mp4") == .video && t("", "video") == .video && t("", "document", "a.mov") == .video)
    #expect(t("audio/ogg") == .audio && t("", "voice") == .audio && t("", "audio") == .audio && t("", "document", "a.opus") == .audio)
    #expect(t("application/pdf") == .pdf && t("application/octet-stream", "document", "Report.PDF") == .pdf)
    #expect(t("application/zip") == .archive && t("application/x-rar-compressed") == .archive && t("", "document", "a.tar.gz") == .archive)
    #expect(t("application/x-7z-compressed") == .archive && t("application/gzip") == .archive)
    #expect(t("text/markdown") == .document && t("application/msword") == .document)
    #expect(t("application/vnd.openxmlformats-officedocument.wordprocessingml.document") == .document)
    #expect(t("application/vnd.oasis.opendocument.text") == .document && t("application/rtf") == .document && t("application/epub+zip") == .document)
    #expect(t("application/octet-stream", "document", "data.json") == .document && t("", "document", "deck.key") == .document)
    #expect(t("application/octet-stream", "document", "thing.bin") == .other && t("application/json") == .other)
    // In the gateway's order: an image named .pdf is an image; a PDF mime named .zip is a PDF.
    #expect(t("image/jpeg", "document", "scan.pdf") == .image)
    #expect(t("application/pdf", "document", "a.zip") == .pdf)
  }

  @Test func theServersKindWinsAndTranscriptsStayTranscripts() {
    #expect(Self.file("a.bin", type: "pdf").fileType == .pdf)
    #expect(Self.file("a.png", mime: "image/png", type: "nonsense").fileType == .image)
    #expect(Self.file("Sync.txt", mime: "text/plain", kind: "transcript", type: "document").fileType == .transcript)
    #expect(Self.file("x.pdf", type: "transcript").fileType == .pdf)
    let json = #"{"fileId":"f1","name":"a.zip","mimeType":"application/zip","type":"archive"}"#
    let decoded = try? JSONDecoder().decode(FileItem.self, from: Data(json.utf8))
    #expect(decoded?.type == "archive" && decoded?.fileType == .archive)
    let old = try? JSONDecoder().decode(FileItem.self, from: Data(#"{"fileId":"f1","name":"a.zip"}"#.utf8))
    #expect(old?.type == nil && old?.fileType == .archive)
  }

  // MARK: sort

  static let mixed: [FileItem] = [
    file("b.pdf", mime: "application/pdf", size: 3_000, chatTitle: "Trip", date: at(2026, 11, 18, 9)),
    file("a10.png", mime: "image/png", size: 10, chatTitle: "Chat A", date: at(2026, 11, 17)),
    file("a9.zip", mime: "application/zip", size: 500, chatTitle: "Banks", date: at(2026, 10, 2)),
    file("C.md", mime: "text/markdown", size: 3_000, chatTitle: "Chat A", date: at(2026, 11, 18, 10)),
  ]

  func order(_ s: FileSort, _ items: [FileItem] = FilesQueryTests.mixed) -> [String] {
    FilesQuery.rows(items, query: "", hits: nil, filters: FileFilters(), sort: s, now: Self.now, calendar: Self.cal).map(\.item.name)
  }

  @Test func sortsByEachColumnBothWays() {
    #expect(order(.newest) == ["C.md", "b.pdf", "a10.png", "a9.zip"])
    #expect(order(FileSort(.date, ascending: true)) == ["a9.zip", "a10.png", "b.pdf", "C.md"])
    // Finder's order: numbers as numbers, any case.
    #expect(order(FileSort(.name)) == ["a9.zip", "a10.png", "b.pdf", "C.md"])
    #expect(order(FileSort(.name, ascending: false)) == ["C.md", "b.pdf", "a10.png", "a9.zip"])
    // Largest first; the same size: newest first.
    #expect(order(FileSort(.size)) == ["C.md", "b.pdf", "a9.zip", "a10.png"])
    #expect(order(FileSort(.size, ascending: true)) == ["a10.png", "a9.zip", "C.md", "b.pdf"])
    // Kind A to Z by its name: Archive, Document, Image, PDF.
    #expect(order(FileSort(.kind)) == ["a9.zip", "C.md", "a10.png", "b.pdf"])
    // Chat A to Z, newest first inside a chat.
    #expect(order(FileSort(.chat)) == ["a9.zip", "C.md", "a10.png", "b.pdf"])
    #expect(order(FileSort(.chat, ascending: false)) == ["b.pdf", "C.md", "a10.png", "a9.zip"])
  }

  @Test func eachColumnStartsInItsOwnDirectionAndIsRemembered() {
    #expect(!FileSort(.date).ascending && !FileSort(.size).ascending)
    #expect(FileSort(.name).ascending && FileSort(.kind).ascending && FileSort(.chat).ascending)
    for f in FileSort.Field.allCases { for a in [true, false] {
      let s = FileSort(f, ascending: a)
      #expect(FileSort(stored: s.stored) == s)
    } }
    #expect(FileSort(stored: "garbage") == .newest)
    #expect(FileSort(stored: "size") == FileSort(.size, ascending: false))

    let defaults = UserDefaults(suiteName: "files-sort-\(UUID().uuidString)")!
    let m = FilesModel(backend: FilesStub(), defaults: defaults)
    #expect(m.sort == .newest && m.layout == .grid)
    m.sort = FileSort(.size, ascending: true)
    m.layout = .list
    let again = FilesModel(backend: FilesStub(), defaults: defaults)
    #expect(again.sort == FileSort(.size, ascending: true) && again.layout == .list)
  }

  // MARK: filters

  @Test func filtersCombine() {
    let items = Self.mixed + [Self.file("bot.png", mime: "image/png", chat: 2, chatTitle: "Trip", date: Self.at(2026, 11, 16), from: "bot")]
    func names(_ f: FileFilters) -> Set<String> {
      Set(FilesQuery.rows(items, query: "", hits: nil, filters: f, sort: .newest, now: Self.now, calendar: Self.cal).map(\.item.name))
    }
    #expect(names(FileFilters()).count == 5)
    #expect(names(FileFilters(types: [.image])) == ["a10.png", "bot.png"])
    #expect(names(FileFilters(types: [.image, .pdf])) == ["a10.png", "bot.png", "b.pdf"])
    #expect(names(FileFilters(chatId: 2)) == ["bot.png"])
    #expect(names(FileFilters(from: .bot)) == ["bot.png"])
    #expect(names(FileFilters(from: .owner)).count == 4)
    #expect(names(FileFilters(range: .today)) == ["b.pdf", "C.md"])
    // The week from Monday the 16th: the 16th, 17th and 18th.
    #expect(names(FileFilters(range: .thisWeek)) == ["b.pdf", "C.md", "a10.png", "bot.png"])
    #expect(names(FileFilters(range: .thisMonth)) == ["b.pdf", "C.md", "a10.png", "bot.png"])
    // Both days of a custom range count, whichever was picked first.
    let r = FileDateRange.custom(from: Date(timeIntervalSince1970: Self.at(2026, 11, 17, 23)), to: Date(timeIntervalSince1970: Self.at(2026, 10, 2, 1)))
    #expect(names(FileFilters(range: r)) == ["a9.zip", "a10.png", "bot.png"])
    #expect(names(FileFilters(types: [.image], range: .today)).isEmpty)
    #expect(names(FileFilters(types: [.image], chatId: 1, range: .thisWeek, from: .owner)) == ["a10.png"])
  }

  @Test func transcriptsOnlyWhenAskedFor() {
    let t = Self.file("Kick-off.txt", mime: "text/plain", kind: "transcript", chat: 0, chatTitle: "Office")
    let items = Self.mixed + [t]
    func names(_ f: FileFilters) -> [String] {
      FilesQuery.rows(items, query: "", hits: nil, filters: f, sort: .newest, now: Self.now, calendar: Self.cal).map(\.item.name)
    }
    #expect(!names(FileFilters()).contains("Kick-off.txt"))
    #expect(!names(FileFilters(types: [.document])).contains("Kick-off.txt"))
    #expect(names(FileFilters(types: [.transcript])) == ["Kick-off.txt"])
    // A chat's transcripts are its meetings' (chat 0): the chat filter does not hide them.
    #expect(names(FileFilters(types: [.transcript], chatId: 1)) == ["Kick-off.txt"])
  }

  @Test func chipsInOrderAndEachRemovesItsFilter() {
    var f = FileFilters(types: [.pdf, .image], chatId: 7, range: .thisWeek, from: .bot)
    let chips = f.chips(chatTitle: { $0 == 7 ? "Trip to Golvik" : nil }, calendar: Self.cal)
    #expect(chips.map(\.id) == ["type:image", "type:pdf", "chat", "range", "from"])
    #expect(chips[2].label == "Trip to Golvik")
    f.remove(chips[1]); #expect(f.types == [.image])
    f.remove(chips[2]); #expect(f.chatId == nil)
    f.remove(chips[3]); #expect(f.range == nil)
    f.remove(chips[4]); #expect(f.from == nil)
    f.remove(chips[0]); #expect(f.isEmpty)
    #expect(FileFilters(chatId: 3).chips(chatTitle: { _ in nil }).first?.label == "Chat")
  }

  // MARK: search

  @Test func searchMatchesNamesAndChatsHereAndAddsTheServersFinds() {
    let items = [
      Self.file("Sample plan.pdf", mime: "application/pdf", chatTitle: "Chat A", id: "f1"),
      Self.file("budget.xlsx", chatTitle: "Ёлка party", id: "f2"),
      Self.file("notes.md", mime: "text/markdown", chatTitle: "Trip", id: "f3"),
      Self.file("scan.png", mime: "image/png", chatTitle: "Trip", id: "f4"),
    ]
    func rows(_ q: String, _ hits: [String: FileHit]? = nil, sort: FileSort = FileSort(.name)) -> [FileRow] {
      FilesQuery.rows(items, query: q, hits: hits, filters: FileFilters(), sort: sort, now: Self.now, calendar: Self.cal)
    }
    #expect(rows("SAMPLE").map(\.item.fileId) == ["f1"])
    #expect(rows("sample").first?.nameHighlights == [0..<6])
    // The chat's title; ё as е; every word somewhere.
    #expect(rows("елка").map(\.item.fileId) == ["f2"])
    #expect(rows("trip notes").map(\.item.fileId) == ["f3"])
    #expect(rows("trip zzz").isEmpty)
    #expect(rows("").count == 4)
    // The server: a typo in a name (its highlights), and a match in a file's text (the snippet under it).
    let hits = ["f1": FileHit(titleHighlights: [0..<6], why: ["typo"]),
                "f3": FileHit(snippet: "Day 2: Fjord and the tram", highlights: [7..<12], why: ["partial"]),
                "f9": FileHit(snippet: "not loaded", highlights: [0..<3])]
    let found = rows("smaple", hits)
    #expect(found.map(\.item.fileId) == ["f3", "f1"])
    #expect(found[1].nameHighlights == [0..<6] && found[1].snippet.isEmpty)
    #expect(found[0].snippet == "Day 2: Fjord and the tram" && found[0].highlights == [7..<12])
    // A local match keeps its own highlights; a server hit without a text match shows no snippet.
    let both = rows("sample", ["f1": FileHit(titleHighlights: [1..<2], snippet: "Sample plan", highlights: [])])
    #expect(both.map(\.item.fileId) == ["f1"] && both[0].nameHighlights == [0..<6] && both[0].snippet.isEmpty)
    // Results follow the chosen order.
    let bySize = FilesQuery.rows([Self.file("a.pdf", size: 1, id: "s1"), Self.file("b.pdf", size: 9, id: "s2")], query: "pdf", hits: nil,
                                 filters: FileFilters(), sort: FileSort(.size), now: Self.now, calendar: Self.cal)
    #expect(bySize.map(\.item.fileId) == ["s2", "s1"])
    // Filters apply to what the server found too.
    let filtered = FilesQuery.rows(items, query: "smaple", hits: hits, filters: FileFilters(types: [.pdf]), sort: .newest, now: Self.now, calendar: Self.cal)
    #expect(filtered.map(\.item.fileId) == ["f1"])
  }

  @Test func theServersAnswerIsReadByFile() {
    let r = FindResults(groups: [
      FindGroup(type: "file", title: "Files", total: 2, items: [
        { var i = FindItem(type: "file", ref: "file:f1", title: "a.pdf", snippet: "x sample", highlights: [2..<8], titleHighlights: [], why: ["stem"]); i.fileId = "f1"; return i }(),
        { var i = FindItem(type: "file", ref: "file:f1b", title: "a.pdf", snippet: "other"); i.fileId = "f1"; return i }(),
        FindItem(type: "file", ref: "file:none", title: "no id"),
      ]),
      FindGroup(type: "message", title: "Messages", total: 1, items: [{ var i = FindItem(type: "message", ref: "m", title: ""); i.fileId = "f2"; return i }()]),
    ])
    let hits = FileHit.byFile(r)
    #expect(Set(hits.keys) == ["f1"])
    #expect(hits["f1"]?.snippet == "x sample" && hits["f1"]?.highlights == [2..<8] && hits["f1"]?.why == ["stem"])
  }

  // MARK: groups

  @Test func dateOrderHasDayWeekAndMonthHeaders() {
    let items = [
      Self.file("today.pdf", date: Self.at(2026, 11, 18, 1)),
      Self.file("yesterday.pdf", date: Self.at(2026, 11, 17)),
      Self.file("monday.pdf", date: Self.at(2026, 11, 16)),
      Self.file("sunday.pdf", date: Self.at(2026, 11, 15)),
      Self.file("nov1.pdf", date: Self.at(2026, 11, 1)),
      Self.file("oct.pdf", date: Self.at(2026, 10, 30)),
      Self.file("lastyear.pdf", date: Self.at(2025, 11, 20)),
      Self.file("undated.pdf", date: 0),
    ]
    let rows = FilesQuery.rows(items, query: "", hits: nil, filters: FileFilters(), sort: .newest, now: Self.now, calendar: Self.cal)
    let groups = FileGroups.group(rows, sort: .newest, now: Self.now, calendar: Self.cal)
    #expect(groups.map(\.id) == ["today", "yesterday", "week", "2026-11", "2026-10", "2025-11", "undated"])
    #expect(groups.map { $0.rows.map(\.item.name) } == [["today.pdf"], ["yesterday.pdf"], ["monday.pdf"], ["sunday.pdf", "nov1.pdf"],
                                                         ["oct.pdf"], ["lastyear.pdf"], ["undated.pdf"]])
    #expect(groups[0].title == "Today" && groups[1].title == "Yesterday" && groups[2].title == "This Week")
    #expect(FileGroups.title("2026-11", calendar: Self.cal, locale: Locale(identifier: "en_US")) == "November 2026")
    #expect(FileGroups.title("2026-11", calendar: Self.cal, locale: Locale(identifier: "ru_RU")) == "Ноябрь 2026")
    // Oldest first: the same headers the other way round.
    let up = FileGroups.group(FilesQuery.rows(items, query: "", hits: nil, filters: FileFilters(), sort: FileSort(.date, ascending: true), now: Self.now, calendar: Self.cal),
                              sort: FileSort(.date, ascending: true), now: Self.now, calendar: Self.cal)
    #expect(up.map(\.id) == ["undated", "2025-11", "2026-10", "2026-11", "week", "yesterday", "today"])
    // Any other order: one list without headers.
    let byName = FileGroups.group(rows, sort: FileSort(.name), now: Self.now, calendar: Self.cal)
    #expect(byName.count == 1 && byName[0].title.isEmpty && byName[0].rows.count == items.count)
    #expect(FileGroups.group([], sort: FileSort(.name)).isEmpty)
  }

  @Test func mondayHasNoEarlierThisWeek() {
    let monday = Date(timeIntervalSince1970: Self.at(2026, 11, 16, 9))
    #expect(FileGroups.bucket(Self.at(2026, 11, 15), now: monday, calendar: Self.cal) == "yesterday")
    #expect(FileGroups.bucket(Self.at(2026, 11, 14), now: monday, calendar: Self.cal) == "2026-11")
    #expect(FileGroups.bucket(Self.at(2026, 11, 20), now: monday, calendar: Self.cal) == "today")
  }

  // MARK: the model

  @Test func loadsEveryPageThenAnswersLocally() async {
    let stub = FilesStub()
    await stub.set(pages: [(0..<500).map { Self.file("p1-\($0).pdf", mime: "application/pdf", id: "a\($0)") },
                           [Self.file("last.png", mime: "image/png", id: "z")]])
    let m = FilesModel(backend: stub, defaults: UserDefaults(suiteName: "files-\(UUID().uuidString)")!)
    m.now = { Self.now }
    await m.reload()
    #expect(m.all.count == 501 && m.rows.count == 501)
    let calls = await stub.fileCalls
    #expect(calls.map { $0.before } == [nil, "p1"] && calls.allSatisfy { $0.limit == 500 && $0.chatId == nil })
    m.filters.types = [.image]
    #expect(m.rows.map(\.item.name) == ["last.png"])
    m.filters = FileFilters()
    m.query = "last"
    #expect(m.rows.map(\.item.name) == ["last.png"])
    // The inspector's model loads its chat's files.
    let one = FilesModel(backend: stub, chatId: 42, defaults: UserDefaults(suiteName: "files-\(UUID().uuidString)")!)
    await one.reload()
    let last = await stub.fileCalls.last
    #expect(last?.chatId == 42)
    one.chatId = 5
    #expect(one.chatId == 42 && one.filters.chatId == nil)
    m.chatId = 5
    #expect(m.filters.chatId == 5)
  }

  @Test func theServersAnswerForAnOldQueryIsDropped() async {
    let stub = FilesStub()
    await stub.set(pages: [[Self.file("report.pdf", mime: "application/pdf", id: "f1"), Self.file("photo.png", mime: "image/png", id: "f2")]])
    let m = FilesModel(backend: stub, defaults: UserDefaults(suiteName: "files-\(UUID().uuidString)")!)
    await m.reload()
    m.query = "budget"
    #expect(m.rows.isEmpty)
    await stub.set(find: ["budget": ["f1"]])
    await m.search()
    #expect(m.rows.map(\.item.fileId) == ["f1"] && m.rows.first?.snippet == "budget 2026")
    // He typed on while the server was answering "slow": its answer is not shown for "photo".
    await stub.set(find: ["slow": ["f1"]])
    await stub.hold("slow")
    m.query = "slow"
    let pending = Task { await m.search() }
    await until("the search for slow out") { await stub.asked.contains("slow") }
    m.query = "photo"
    await stub.release()
    await pending.value
    #expect(m.hits == nil)
    #expect(m.rows.map(\.item.fileId) == ["f2"])
    m.query = ""
    await m.search()
    #expect(m.hits == nil && m.rows.count == 2)
  }
}

/// Files in pages and a search that answers from a table (`find`: query → file ids, each with "<query> 2026" as text).
actor FilesStub: Backend {
  let demo = DemoBackend(wordDelay: 0)
  var pages: [[FileItem]] = []
  var answers: [String: [String]] = [:]
  /// Queries asked, and those held unanswered until `release` (a request out when he typed on).
  var asked: [String] = []
  var holding: Set<String> = []
  private var held: [CheckedContinuation<Void, Never>] = []
  var fileCalls: [(before: String?, limit: Int, chatId: Int64?)] = []
  func set(pages: [[FileItem]]) { self.pages = pages }
  func set(find: [String: [String]]) { answers = find }
  func hold(_ q: String) { holding.insert(q) }
  func release() { holding = []; for h in held { h.resume() }; held = [] }
  func no() throws -> Never { throw GatewayError(status: 400, message: "No") }
  func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) {
    fileCalls.append((before, limit, chatId))
    let i = before.flatMap { Int($0.dropFirst()) } ?? 0
    guard i < pages.count else { return ([], nil) }
    return (pages[i], i + 1 < pages.count ? "p\(i + 1)" : nil)
  }
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    guard path == "api/v1/find" else { try no() }
    let q = query.first { $0.name == "q" }?.value ?? ""
    asked.append(q)
    if holding.contains(q) { await withCheckedContinuation { held.append($0) } }
    let items: [[String: Any]] = (answers[q] ?? []).map { id in
      let text = "\(q) 2026"
      return ["type": "file", "kind": "file", "ref": "file:\(id)", "title": id, "snippet": text, "highlights": [[0, q.utf16.count]],
              "titleHighlights": [], "why": ["partial"], "fileId": id, "score": 1]
    }
    return try JSONSerialization.data(withJSONObject: ["query": ["text": q], "groups": [["type": "file", "title": "Files", "total": items.count, "items": items]]])
  }
  func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session { try await demo.login(username: username, password: password, totp: totp, deviceName: deviceName) }
  func chats() async throws -> [Chat] { try await demo.chats() }
  func folders() async throws -> FolderView { try await demo.folders() }
  func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder { try no() }
  func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder { try no() }
  func deleteFolder(id: Int64) async throws { try no() }
  func reorderFolders(ids: [Int64]) async throws -> FolderView { try no() }
  func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder { try no() }
  func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder { try no() }
  func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView { try no() }
  func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, before: before, limit: limit) }
  func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { try await demo.messages(chatId: chatId, after: after, limit: limit) }
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message { try no() }
  func createChat(title: String?) async throws -> Chat { try no() }
  func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat { try no() }
  func deleteChat(chatId: Int64) async throws { try no() }
  func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] { [] }
  func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] { try no() }
  func markRead(chatId: Int64, messageId: Int64) async throws {}
  func upload(fileURL: URL, mimeType: String) async throws -> SuslikKit.Attachment { try no() }
  func fileData(fileId: String) async throws -> Data { try no() }
  func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { try no() }
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { try no() }
  func favourites(limit: Int) async throws -> [Favourite] { [] }
  func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { try no() }
  func dossier(pid: String) async throws -> PersonDossier { try no() }
  func meeting(id: String) async throws -> MeetingDetail { try no() }
  nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> { AsyncThrowingStream { _ in } }
}
