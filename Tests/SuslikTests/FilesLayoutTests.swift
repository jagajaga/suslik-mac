import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

// feature: files.sort_search
/// The Files page laid out offscreen in windows as wide as the owner's (567, 900, 1400, 2057), as icons and as a list,
/// searching with filter chips, and in the inspector (300): the bar's parts (search, Filter, Sort, the view switch) side
/// by side inside the page and none on another, the chips and the count inside, every tile's name inside its tile.
/// `SUSLIK_SNAPSHOTS=DIR swift test --filter FilesLayoutTests` also writes the pictures.
@MainActor @Suite(.serialized) struct FilesLayoutTests {
  static func store() async -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: FilesFixture(), outbox: Outbox(url: nil))
    await s.refresh()
    return s
  }

  static func model(_ store: Store, layout: FilesLayout, sort: FileSort = .newest, query: String = "", filters: FileFilters = FileFilters(),
                    chatId: Int64? = nil) -> FilesModel {
    let m = FilesModel(backend: store.backend, chatId: chatId, defaults: UserDefaults(suiteName: "files-layout-\(UUID().uuidString)")!)
    m.layout = layout; m.sort = sort; m.query = query; m.filters = filters
    return m
  }

  struct Case: Sendable {
    var name: String
    var layout: FilesLayout
    var sort: FileSort = .newest
    var query = ""
    var filters = FileFilters()
    var select = 0
  }

  static let cases: [Case] = [
    Case(name: "grid", layout: .grid, select: 2),
    Case(name: "list", layout: .list, select: 2),
    Case(name: "list-name", layout: .list, sort: FileSort(.name)),
    Case(name: "search-list", layout: .list, query: "budget", filters: FileFilters(types: [.pdf, .document], range: .thisMonth, from: .owner)),
    Case(name: "search-grid", layout: .grid, query: "budget", filters: FileFilters(types: [.pdf, .document], range: .thisMonth, from: .owner)),
  ]

  @Test(arguments: [567, 900, 1400, 2057] as [CGFloat])
  func thePageFitsItsWindow(_ width: CGFloat) async throws {
    let store = await Self.store()
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for c in Self.cases {
      for (look, lookName) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        let model = Self.model(store, layout: c.layout, sort: c.sort, query: c.query, filters: c.filters)
        await model.reload()
        let ids = Set(model.rows.prefix(c.select).map(\.id))
        let at = "\(c.name) at \(Int(width)) \(lookName)"
        #expect(!model.rows.isEmpty, "\(at): no files")
        try await check(FilesBrowser(store: store, model: model, selection: ids), size: NSSize(width: width, height: 760), look: look, at: at,
                        tiles: c.layout == .grid ? model.rows.prefix(8).map(\.id) : [], chips: !c.filters.isEmpty, list: c.layout == .list,
                        file: dir.map { "\($0)/files-\(c.name)-\(Int(width))-\(lookName).png" })
      }
    }
  }

  @Test func theInspectorsNarrowPageFits() async throws {
    let store = await Self.store()
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    for (width, query) in [(240, ""), (300, ""), (300, "budget"), (420, "")] as [(CGFloat, String)] {
      let model = Self.model(store, layout: .list, query: query, filters: query.isEmpty ? FileFilters() : FileFilters(types: [.pdf]), chatId: 101)
      await model.reload()
      try await check(FilesBrowser(store: store, model: model, compact: true), size: NSSize(width: width, height: 640), look: .aqua,
                      at: "inspector \(Int(width)) \(query)", tiles: model.rows.prefix(4).map(\.id), chips: !query.isEmpty, view: false,
                      file: dir.map { "\($0)/files-inspector-\(Int(width))\(query.isEmpty ? "" : "-search").png" })
    }
  }

  func check(_ view: FilesBrowser, size: NSSize, look: NSAppearance.Name, at: String, tiles: [String], chips: Bool, list: Bool = false, view hasView: Bool = true,
             file: String?) async throws {
    let probe = FindLayoutProbe()
    let rep = await Offscreen.draw(view.environment(\.findLayoutProbe, probe).environment(\.backend, view.store.backend), size: size, look: look, settle: 1.2)
    if let file { try Offscreen.write(rep, file) }
    let parts = probe.frames["files"] ?? [:]
    let page = try #require(parts["browser"], "\(at): the page was not laid out")
    #expect(abs(page.width - size.width) < 1, "\(at): page \(page)")
    func inside(_ r: CGRect, _ name: String) {
      #expect(r.minX >= page.minX - 0.5 && r.maxX <= page.maxX + 0.5 && r.width > 4, "\(at): \(name) \(r) is not inside the page \(page)")
      // And inside the window: a bar wider than the page spills out of both (the inspector at 240 once did).
      #expect(r.minX >= -0.5 && r.maxX <= size.width + 0.5, "\(at): \(name) \(r) is outside the \(Int(size.width)) window")
    }
    var bar: [(String, CGRect)] = []
    for name in ["search", "filter", "sort"] + (hasView ? ["view"] : []) {
      let r = try #require(parts[name], "\(at): no \(name)")
      inside(r, name)
      bar.append((name, r))
    }
    for (i, a) in bar.enumerated() { for b in bar.dropFirst(i + 1) {
      #expect(!a.1.insetBy(dx: 0.5, dy: 0.5).intersects(b.1), "\(at): \(a.0) \(a.1) overlaps \(b.0) \(b.1)")
    } }
    #expect((parts["search"]?.width ?? 0) >= 150, "\(at): the search field is squeezed to \(parts["search"]?.width ?? 0)")
    if chips {
      let count = try #require(parts["count"], "\(at): no count")
      inside(count, "count")
      let chipFrames = parts.filter { $0.key.hasPrefix("chip:") }
      #expect(!chipFrames.isEmpty, "\(at): no chips")
      for (k, r) in chipFrames where r.maxX < count.minX { #expect(r.minY >= (parts["search"]?.maxY ?? 0), "\(at): \(k) \(r) is above the search") }
    }
    // The list's last column is on screen (no horizontal scrolling to see what kind a file is).
    if list { #expect(probe.frames.keys.contains { $0.hasPrefix("cell:") }, "\(at): no list cells were laid out") }
    for (key, parts) in probe.frames where key.hasPrefix("cell:") {
      if let kind = parts["kind"] { #expect(kind.maxX <= size.width + 0.5 && kind.minX >= 0, "\(at): the Kind of \(key) is at \(kind), outside the window") }
    }
    // Tiles in one row start at the same height (a tile with more text under it does not lift its picture).
    // Every tile laid out (the server's matches join the list after the first frame, so not only [tiles]).
    let tops = probe.frames.filter { $0.key.hasPrefix("tile:") }.compactMap { $0.value["tile"] }
    // The grid is lazy: the tiles on screen at least (two rows of them in the wide windows).
    #expect(tiles.isEmpty || tops.count >= min(tiles.count, 2), "\(at): only \(tops.count) of \(tiles.count) tiles were laid out")
    for a in tops { for b in tops where abs(a.midY - b.midY) < a.height / 2 && a != b {
      #expect(abs(a.minY - b.minY) < 0.5, "\(at): tiles side by side start at \(a.minY) and \(b.minY)")
    } }
    for id in tiles {
      guard let t = probe.frames["tile:\(id)"], let tile = t["tile"], let name = t["name"] else { continue }
      inside(tile, "tile \(id)")
      #expect(name.minX >= tile.minX - 0.5 && name.maxX <= tile.maxX + 0.5, "\(at): the name of \(id) \(name) leaves its tile \(tile)")
    }
  }
}

/// Files of every kind over two months in four chats (both senders), and a search that finds "budget" inside two of
/// them (as the gateway does with a file's text).
actor FilesFixture: Backend {
  let demo = DemoBackend(wordDelay: 0)
  func no() throws -> Never { throw GatewayError(status: 400, message: "No") }

  static let files: [FileItem] = {
    let now = Date().timeIntervalSince1970
    let day = 86_400.0
    let chats: [(Int64, String)] = [(101, "Chat A"), (102, "Trip to Golvik"), (104, "Chat B, with a very long chat title that runs on past the column"), (103, "Банк и налоги")]
    let names: [(String, String, Int64)] = [
      ("harbour-lofts.png", "image/png", 48_200), ("Budget 2027 — final, signed by both parties.pdf", "application/pdf", 2_480_000),
      ("itinerary.md", "text/markdown", 1_240), ("list-1.csv", "text/csv", 2_310), ("voice.ogg", "audio/ogg", 23_000),
      ("file-3.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document", 88_000),
      ("golvik-plan.png", "image/png", 30_000), ("export.zip", "application/zip", 1_288_152), ("walk.mov", "video/quicktime", 48_000_000),
      ("data.bin", "application/octet-stream", 512), ("Выписка за октябрь.pdf", "application/pdf", 310_000), ("notes.txt", "text/plain", 4_100),
    ]
    let ages: [Double] = [0.05, 0.2, 1.1, 1.4, 2.5, 4, 6, 9, 15, 24, 33, 40, 47, 52, 61, 70]
    var out: [FileItem] = []
    var n: Int64 = 0
    for (i, age) in ages.enumerated() {
      for k in 0..<2 {
        let (name, mime, size) = names[(i * 2 + k) % names.count]
        let (chatId, title) = chats[(i + k) % chats.count]
        n += 1
        let id = name == "harbour-lofts.png" ? "demo-photo" : name == "golvik-plan.png" ? "demo-plan" : "fx-\(n)"
        out.append(FileItem(fileId: id, name: name, mimeType: mime, size: size, kind: mime.hasPrefix("image/") ? "photo" : mime.hasPrefix("audio/") ? "audio" : "document",
                            chatId: chatId, chatTitle: title, messageId: n, date: now - age * day - Double(k) * 600, from: (i + k) % 3 == 0 ? "bot" : "owner"))
      }
    }
    return out
  }()

  func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) {
    (Self.files.filter { chatId == nil || $0.chatId == chatId }, nil)
  }
  func fileData(fileId: String) async throws -> Data {
    guard fileId.hasPrefix("demo-") else { try no() }
    return DemoFiles.data(fileId)
  }
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    guard path == "api/v1/find" else { return try await demo.sectionsData(method, path, query: query, body: body) }
    let q = query.first { $0.name == "q" }?.value ?? ""
    var items: [[String: Any]] = []
    if q.lowercased().hasPrefix("budget") {
      for f in Self.files where f.name.hasSuffix(".csv") || f.name.hasSuffix(".docx") {
        let text = "Item 1: the budget for 2027 covers twelve months of rent and the equipment for the second phase"
        let lo = (text as NSString).range(of: "budget").location
        items.append(["type": "file", "kind": "file", "ref": "file:\(f.fileId)", "title": f.name, "snippet": text, "highlights": [[lo, lo + 6]],
                      "titleHighlights": [], "why": ["stem"], "fileId": f.fileId, "score": 1])
      }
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
  func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { try no() }
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { try no() }
  func favourites(limit: Int) async throws -> [Favourite] { [] }
  func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { try no() }
  func dossier(pid: String) async throws -> PersonDossier { try no() }
  func meeting(id: String) async throws -> MeetingDetail { try no() }
  nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> { AsyncThrowingStream { _ in } }
}
