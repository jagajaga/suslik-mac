import Foundation
import Observation

/// Memory ▸ Contours for one account (Mac and iPhone alike): the page, the proposal, a contour's review queue or search,
/// the source floors and the statements, each drawn from what this device kept at once and refreshed in the background
/// (one Freshness each, the app's one indicator); his changes drawn as made at once and sent through the account's
/// ContourQueue. The changes that need the server first (a preview and what it confirms, a fresh proposal, saving the
/// proposal) are refused offline with the server's own `needsServer` words, kept from the last answer.
@MainActor @Observable
public final class ContoursModel {
  /// A line for the screen he is on, in the server's words: why an answer was refused, a conflict, "needs the server".
  public struct Notice: Equatable, Sendable {
    public var text: String
    public var bad: Bool
    public var id = UUID()
    public init(text: String, bad: Bool) { self.text = text; self.bad = bad }
  }

  /// The page as the server last said it (nil before, and on a server without circles).
  public private(set) var page: ContoursPage?
  /// Whether the server has contours: nil until it answers, false on 404, 403 or 501 (no Contours entry at all).
  public private(set) var available: Bool?
  public let fresh = Freshness()
  public private(set) var proposal: ContourProposal?
  public let proposalFresh = Freshness()
  public private(set) var floors: ContourFloors?
  public let floorsFresh = Freshness()
  public private(set) var statements: Statements?
  public let statementsFresh = Freshness()
  /// The items on screen: a contour's review queue, or its search ("Find items to quote").
  public private(set) var items: ContourItems?
  public private(set) var itemsKey: String?
  public let itemsFresh = Freshness()
  public private(set) var notice: Notice?
  /// The words of every answer read, the newest over older ones: `needsServer` is known offline too.
  public private(set) var words = ContourWords()
  public let queue: ContourQueue
  @ObservationIgnored public let backend: SectionsBackend
  /// What became of each change sent, by its key (a statement's editor reads its refusal).
  @ObservationIgnored private var results: [String: ContourOutcome] = [:]
  /// Items he answered in the list on screen, until it is read again: they left it at once.
  private var answered: Set<String> = []
  /// His quotable marks on the list on screen, until it is read again.
  private var quoted: [String: Bool] = [:]
  /// How often the page is read while the host proposes, and while it sorts; and how often waiting changes are tried.
  @ObservationIgnored public var proposingEvery: Duration = .seconds(3)
  @ObservationIgnored public var otherwiseEvery: Duration = .seconds(20)

  public init(backend: SectionsBackend, queue: ContourQueue = ContourQueue(url: nil)) {
    self.backend = backend
    self.queue = queue
    for f in [fresh, proposalFresh, floorsFresh, statementsFresh, itemsFresh] { f.keeps = backend.keepsAnswers }
    queue.onOutcome = { [weak self] w, o in self?.took(w, o) }
  }

  // MARK: what the screens draw

  /// The page with his changes still on their way (a new name, a flag) drawn as made.
  /// Circles' signing of what changed here (`contours.set`, `statement.mark`, `quote.mark`), where the server has
  /// circles and this device approves; nil before circles.
  @ObservationIgnored public weak var signing: (any ContoursSigning)?

  public var shown: ContoursPage? {
    guard var p = page else { return nil }
    for w in queue.pending where w.kind == .patch {
      guard var c = p[id: w.target] else { continue }
      let j = w.json
      if let n = j["name"].str { c.name = n }
      for f in [ContourFlag.neverOut, ContourFlag.quotableOk] {
        if let on = j[f].bool, let i = c.flags.firstIndex(where: { $0.id == f }) { c.flags[i].on = on }
      }
      p = p.replacing(c)
    }
    return p
  }

  public func contour(_ id: String) -> Contour? { shown?[id: id] }

  /// The items of the list on screen as he left them: an answered one gone at once (in a review), a mark drawn as made.
  public var shownItems: [ContourItems.Item] {
    guard let items else { return [] }
    let review = itemsKey?.hasPrefix("review:") == true
    var out = items.items
    for w in queue.pending where w.kind == .label {
      for e in w.json["items"].array {
        guard let a = ContourAnswer(rawValue: e["do"].string) else { continue }
        if a.answers { if review { out.removeAll { $0.ref == e["ref"].string } } }
        else if let i = out.firstIndex(where: { $0.ref == e["ref"].string }) { out[i].quote?.on = a == .quote }
      }
    }
    if review { out.removeAll { answered.contains($0.ref) } }
    for (ref, on) in quoted { if let i = out.firstIndex(where: { $0.ref == ref }) { out[i].quote?.on = on } }
    return out
  }

  /// The floors with his confirmations still on their way drawn as made.
  public var shownFloors: ContourFloors? {
    guard var f = floors else { return nil }
    for w in queue.pending where w.kind == .floors {
      for e in w.json["floors"].array {
        guard let i = f.sources.firstIndex(where: { $0.id == e["source"].string }) else { continue }
        f.sources[i].floor = e["contours"].array.compactMap(\.str)
        f.sources[i].confirmed = true
      }
    }
    return f
  }

  /// The statements with the ones written, changed or deleted here and not yet sent drawn as made.
  public var shownStatements: [Statements.Statement] {
    var list = statements?.statements ?? []
    for w in queue.pending {
      let j = w.json
      let ids = j["contours"].array.compactMap(\.str)
      switch w.kind {
      case .statementAdd:
        list.append(Statements.Statement(id: w.target, text: j["text"].string, contours: ids, line: statements?.names(ids) ?? ""))
      case .statementEdit:
        guard let i = list.firstIndex(where: { $0.id == w.target }) else { continue }
        if let t = j["text"].str { list[i].text = t }
        if j["contours"].exists { list[i].contours = ids; list[i].line = statements?.names(ids) ?? list[i].line }
      case .statementDelete:
        list.removeAll { $0.id == w.target }
      default: continue
      }
    }
    return list
  }

  /// A change of [target] (an item, a contour, a statement, a source) waits for the server.
  public func isPending(_ target: String) -> Bool { queue.isPending(target) }

  /// What a change that needs the server says when it cannot have it: the server's words, kept from its last answer.
  public var needsServer: String { words["needsServer"] }

  public func dismissNotice() { notice = nil }

  // MARK: reading

  /// The page: what this device kept at once, then the server's.
  public func load() async {
    await fresh.load({ [backend] in try await backend.contours() }) { [weak self] p in self?.take(p) }
    if fresh.problem == nil, let c = shown?.contours { await signing?.contoursLoaded(c) }
  }

  /// Whether the server has contours, read once (the Memory page's entry).
  public func loadIfNeeded() async {
    if available == nil { await load() }
  }

  /// While a contours screen is shown: the page read again every few seconds while the host proposes (and while it
  /// sorts, less often), and the changes waiting tried again.
  public func follow() async {
    while !Task.isCancelled {
      try? await Task.sleep(for: page?.state == .proposing ? proposingEvery : otherwiseEvery)
      if Task.isCancelled { return }
      if !queue.isEmpty { await send() }
      if page?.state == .proposing || page?.state == .labelling { await load() }
    }
  }

  public func loadProposal() async {
    await proposalFresh.load({ [backend] in try await backend.contourProposal() }) { [weak self] p in
      self?.proposal = p
      self?.learn(p.words)
    }
  }

  /// While the proposal screen is shown and the host still works on it: read again every few seconds.
  public func followProposal() async {
    while !Task.isCancelled, proposal?.state == .working || proposal?.state == ContourProposal.State.none && page?.state == .proposing {
      try? await Task.sleep(for: proposingEvery)
      if Task.isCancelled { return }
      await loadProposal()
    }
  }

  public func loadFloors() async {
    await floorsFresh.load({ [backend] in try await backend.contourFloors() }) { [weak self] f in
      self?.floors = f
      self?.learn(f.words)
    }
  }

  public func loadStatements() async {
    await statementsFresh.load({ [backend] in try await backend.statements() }) { [weak self] s in
      self?.statements = s
      self?.learn(s.words)
    }
  }

  /// [id]'s review queue (a contour, or "unsorted").
  public func loadReview(_ id: String) async { await loadItems("review:\(id)") { [backend] in try await backend.contourReview(id) } }

  /// [id]'s facts matching [q]; under 2 characters, none (the server asks for 2).
  public func search(_ id: String, _ q: String) async {
    let q = q.trimmingCharacters(in: .whitespacesAndNewlines)
    guard q.count >= 2 else {
      // Nothing asked yet: no list (the server asks for 2 characters).
      itemsKey = "search:\(id):"; items = nil; answered = []; quoted = [:]; itemsFresh.reset()
      return
    }
    await loadItems("search:\(id):\(q)") { [backend] in try await backend.contourSearch(id, q) }
  }

  private func loadItems(_ key: String, _ read: @escaping () async throws -> ContourItems) async {
    if itemsKey != key {
      // Another list: none of the one before is drawn under its title, and what this device kept of this one shows at once.
      itemsKey = key; items = nil; answered = []; quoted = [:]; itemsFresh.reset()
    }
    await itemsFresh.load(read) { [weak self] l in
      guard let self, self.itemsKey == key else { return }
      self.items = l
      self.learn(l.words)
      // What the server has now says it; what still waits stays drawn as made.
      self.answered = self.answered.filter { self.queue.isPending($0) }
      self.quoted = self.quoted.filter { self.queue.isPending($0.key) }
    }
  }

  /// The list on screen, read again (a `stale` answer: the item changed since it was shown).
  public func reloadItems() async {
    guard let key = itemsKey else { return }
    let p = key.split(separator: ":", maxSplits: 2).map(String.init)
    if p.first == "review", p.count >= 2 { await loadReview(p[1]) }
    else if p.first == "search", p.count == 3 { await search(p[1], p[2]) }
  }

  // MARK: the first run

  /// "Suggest my contours": the host reads a sample and proposes (needs the server).
  public func propose() async {
    guard let p = await online({ [backend] in try await backend.proposeContours() }) else { return }
    take(p)
  }

  /// Saves the list he edited, once (needs the server): nil when saved, else the server's words (an empty name, a name
  /// twice…).
  public func saveProposal(_ list: [ContourDraft]) async -> String? {
    var refusal: String?
    let p = await online({ [backend] in try await backend.saveContours(list) }, refused: { refusal = $0 })
    if let p { take(p); await signing?.contoursChanged(shown?.contours ?? []); return nil }
    return refusal ?? notice?.text
  }

  // MARK: changing a contour

  /// A new name: queued (it changes the name only), drawn at once.
  public func rename(_ c: Contour, to name: String) async {
    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !n.isEmpty, n != c.name else { return }
    await patch(c, ["name": n], slot: "name")
  }

  /// A flag switched (never leaves, may be quoted): queued, drawn at once.
  public func setFlag(_ c: Contour, _ flag: String, on: Bool) async {
    await patch(c, [flag: on], slot: flag)
  }

  private func patch(_ c: Contour, _ fields: [String: Any], slot: String) async {
    var body = fields
    body["version"] = c.version
    queue.add(ContourWrite(kind: .patch, method: "PATCH", path: "api/v1/contours/\(GraphQuery.seg(c.id))", body: body, target: c.id,
                           slot: "patch:\(c.id):\(slot)"))
    await send()
    await signing?.contoursChanged(shown?.contours ?? [])
  }

  /// What [change] will cost, before he confirms it (needs the server).
  public func preview(_ change: ContourChange) async -> ContourPreview? {
    await online({ [backend] in try await backend.previewContour(change) })
  }

  /// [change], once he confirmed its preview (needs the server): true when the server took it. A 409 draws the
  /// contour as it is now, with the server's words.
  @discardableResult
  public func apply(_ change: ContourChange) async -> Bool {
    let body: [String: Any]?, method: String, path: String
    var query: [URLQueryItem] = []
    switch change {
    case .describe(let c, let text):
      (method, path, body) = ("PATCH", "api/v1/contours/\(GraphQuery.seg(c.id))", ["version": c.version, "description": text])
    case .merge(let a, let b):
      (method, path, body) = ("POST", "api/v1/contours/merge", ["from": a.id, "into": b.id, "versions": [a.id: a.version, b.id: b.version]])
    case .split(let c, let x, let y):
      (method, path, body) = ("POST", "api/v1/contours/split", ["id": c.id, "version": c.version,
                                                                 "into": [["name": x.name, "description": x.description], ["name": y.name, "description": y.description]]])
    case .delete(let c):
      (method, path, body) = ("DELETE", "api/v1/contours/\(GraphQuery.seg(c.id))", nil)
      query = [URLQueryItem(name: "version", value: String(c.version))]
    case .add(let d):
      (method, path, body) = ("POST", "api/v1/contours", ["contours": [d.body]])
    }
    let p = await online({ [backend] in
      try ContoursPage.parse(try await backend.sectionsData(method, path, query: query, body: body.map(JSONBody.data)))
    })
    guard let p else { return false }
    take(p)
    await signing?.contoursChanged(shown?.contours ?? [])
    return true
  }

  // MARK: the review queue and quotable marks

  /// His answer on [item]: queued and sent; a review answer takes it off the list at once, a mark is drawn as made.
  public func answer(_ item: ContourItems.Item, _ a: ContourAnswer, contour: String? = nil) async {
    var e: [String: Any] = ["ref": item.ref, "sha256": item.sha256, "do": a.rawValue]
    if let contour { e["contour"] = contour }
    if a.answers { answered.insert(item.ref) } else { quoted[item.ref] = a == .quote }
    queue.add(ContourWrite(kind: .label, method: "POST", path: "api/v1/contours/labels", body: ["items": [e]], target: item.ref,
                           slot: "label:\(item.ref):\(a.answers ? "answer" : "quote")"))
    await send()
    if a == .quote { await signing?.quoteMarked(ref: item.ref, text: item.text, contours: item.contours.map(\.id)) }
  }

  // MARK: floors

  /// [source]'s floor confirmed as [contours] (empty: "no floor"): queued, drawn at once.
  public func confirmFloor(_ source: String, _ contours: [String]) async {
    queue.add(ContourWrite(kind: .floors, method: "PUT", path: "api/v1/contours/floors",
                           body: ["floors": [["source": source, "contours": contours]]], target: source, slot: "floors:\(source)"))
    await send()
  }

  // MARK: statements

  /// A statement written ([id] nil) or changed: queued and sent. → the server's refusal in its words (a statement that
  /// names someone else), or nil when it is saved or waits for the server.
  public func saveStatement(id: String?, text: String, contours: [String]) async -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let w: ContourWrite
    if let id {
      w = ContourWrite(kind: .statementEdit, method: "PATCH", path: "api/v1/statements/\(GraphQuery.seg(id))", body: ["text": t, "contours": contours],
                       target: id, slot: "statement:\(id)")
    } else {
      let key = UUID().uuidString.lowercased()
      w = ContourWrite(kind: .statementAdd, method: "POST", path: "api/v1/statements", body: ["text": t, "contours": contours],
                       target: "new:\(key)", slot: "statement:new:\(key)", id: key)
    }
    queue.add(w)
    await send()
    if case .refused(let words, _) = results.removeValue(forKey: w.id) { return words }
    // its receivers, signed once the statement has the server's id (a new one written offline waits for the next save)
    if let sid = id ?? statements?.statements.last(where: { $0.text == t })?.id {
      await signing?.statementSaved(id: sid, text: t, contours: contours)
    }
    return nil
  }

  public func deleteStatement(_ id: String) async {
    // One written here: it just goes when it never went out; one that may have reached the server is deleted once the
    // server has given it its id.
    if id.hasPrefix("new:") {
      if let w = queue.waiting(id).first { queue.cancel(w.id) }
      return
    }
    queue.add(ContourWrite(kind: .statementDelete, method: "DELETE", path: "api/v1/statements/\(GraphQuery.seg(id))", body: nil,
                           target: id, slot: "statement:\(id)"))
    await send()
  }

  // MARK: sending and taking answers

  public func send() async { await queue.flush(backend) }

  /// What became of a change sent: the answer taken in, or what it drew put back with the server's words.
  private func took(_ w: ContourWrite, _ o: ContourOutcome) {
    results[w.id] = o
    switch o {
    case .later:
      return
    case .done(let data):
      switch w.kind {
      case .label:
        guard let r = try? ContourLabelResult.parse(data) else { return }
        for x in r.refused { undo(x.ref) }
        if let why = r.refused.first?.why, !why.isEmpty { notice = Notice(text: why, bad: true) }
        if !r.stale.isEmpty {
          for ref in r.stale { undo(ref) }
          Task { await self.reloadItems() }
        }
      case .patch:
        if let p = try? ContoursPage.parse(data) { take(p) }
      case .floors:
        if let f = try? ContourFloors.parse(data) { floors = f; learn(f.words) }
      case .statementAdd, .statementEdit, .statementDelete:
        if let s = try? Statements.parse(data) { statements = s; learn(s.words) }
      }
    case .conflict(let c, let words):
      if let c, let p = page { page = p.replacing(c) }
      notice = Notice(text: words, bad: true)
    case .refused(let words, _):
      if w.kind == .label { undo(w.target) }
      // A statement's refusal is its editor's to say (it stays open with it); the others are said on the screen.
      if w.kind != .statementAdd && w.kind != .statementEdit { notice = Notice(text: words, bad: true) }
    }
  }

  private func undo(_ ref: String) {
    answered.remove(ref)
    quoted[ref] = nil
  }

  private func take(_ p: ContoursPage?) {
    available = p != nil
    page = p
    if let p { learn(p.words) }
  }

  private func learn(_ w: ContourWords) { words = words.merging(w) }

  /// A change that needs the server now: its answer, or nil with the reason said (offline: the server's
  /// `needsServer`; a refusal: its words, to [refused] when given, else as the notice; a 409: the contour as it is now).
  private func online<T>(_ call: @escaping () async throws -> T, refused: ((String) -> Void)? = nil) async -> T? {
    do {
      // Each with a key of its own: a resend of it by the network runs once on the gateway.
      let v = try await Idempotency.$key.withValue(UUID().uuidString.lowercased()) { try await call() }
      notice = nil
      return v
    } catch {
      switch ContourQueue.outcome(error) {
      case .later, .done:
        notice = Notice(text: needsServer.isEmpty ? PlainReason.of(error) : needsServer, bad: false)
      case .conflict(let c, let words):
        if let c, let p = page { page = p.replacing(c) }
        notice = Notice(text: words, bad: true)
      case .refused(let words, _):
        if let refused { refused(words) } else { notice = Notice(text: words, bad: true) }
      }
      return nil
    }
  }

  /// The tests' and the captures' own answers.
  public func show(page p: ContoursPage?) { take(p) }
}

/// A screen of Memory ▸ Contours (the Mac's Memory part, the iPhone's pushed screen; a link's "memory:<rawValue>").
public enum ContourRoute: Hashable, Sendable {
  case page, proposal, floors, statements
  /// A contour's own page.
  case contour(String)
  /// A contour's review queue, or "unsorted"'s.
  case review(String)
  /// "Find items to quote" in a contour (nil: the first that may be quoted).
  case quote(String?)

  public var rawValue: String {
    switch self {
    case .page: "contours"
    case .proposal: "contours-proposal"
    case .floors: "contours-floors"
    case .statements: "contours-statements"
    case .contour(let id): "contour-\(id)"
    case .review(let id): "contour-review-\(id)"
    case .quote(let id): id.map { "contour-quote-\($0)" } ?? "contour-quote"
    }
  }

  public init?(rawValue r: String) {
    switch r {
    case "contours": self = .page
    case "contours-proposal": self = .proposal
    case "contours-floors": self = .floors
    case "contours-statements": self = .statements
    case "contour-quote": self = .quote(nil)
    default:
      if r.hasPrefix("contour-review-"), r.count > 15 { self = .review(String(r.dropFirst(15))) }
      else if r.hasPrefix("contour-quote-"), r.count > 14 { self = .quote(String(r.dropFirst(14))) }
      else if r.hasPrefix("contour-"), r.count > 8 { self = .contour(String(r.dropFirst(8))) }
      else { return nil }
    }
  }
}

/// What the Contours page shows, part by part, for the page as the server says it (§15.1's first run, then the list).
public enum ContoursHome {
  public enum Part: Hashable, Sendable { case banner, estimate, waiting, action, progress, contours, unsorted, links, cost, add }

  public static func parts(_ p: ContoursPage) -> [Part] {
    var out: [Part] = []
    if p.banner != nil { out.append(.banner) }
    switch p.state {
    case .start:
      if p.estimate != nil { out.append(.estimate) }
    case .proposing:
      out.append(.waiting)
    case .labelling:
      if p.progress != nil { out.append(.progress) }
    case .proposal, .floors, .ready:
      break
    }
    // The first run's one step (start: suggest; proposal: open it; floors: set them), whenever the server offers it.
    if let a = p.action, !a.label.isEmpty, action(a.id) != nil { out.append(.action) }
    let listed = p.state != .start && p.state != .proposing && p.state != .proposal
    if listed, !p.contours.isEmpty { out.append(.contours) }
    if listed, !p.contours.isEmpty, p.unsorted != nil { out.append(.unsorted) }
    if listed, !p.links.isEmpty { out.append(.links) }
    if listed, !p.contours.isEmpty, !p.words["addContour"].isEmpty { out.append(.add) }
    if listed, p.cost != nil { out.append(.cost) }
    return out
  }

  /// What the page's action does: ask for a proposal, or open the screen of the next step.
  public enum Act: Equatable, Sendable { case propose, open(ContourRoute) }

  public static func action(_ id: String) -> Act? {
    switch id {
    case "propose": .propose
    case "proposal": .open(.proposal)
    case "floors": .open(.floors)
    default: nil
    }
  }

  /// The Memory page's row under its title: where the first run is, the sorting's progress, or what waits for him.
  public static func entryDetail(_ p: ContoursPage) -> String {
    switch p.state {
    case .start: p.estimate?.text ?? p.text
    case .proposing, .proposal, .floors: p.banner?.text ?? p.action?.label ?? p.text
    case .labelling: p.progress?.text ?? p.text
    case .ready: p.unsorted?.line ?? p.text
    }
  }

  /// An item's source and when it is from, in this device's zone: "Telegram groups · 14:05".
  public static func itemLine(_ i: ContourItems.Item, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                              locale: Locale = .autoupdatingCurrent) -> String {
    [i.source, i.at.map { When.unbreakable(When.clock($0, now: now, calendar: calendar, locale: locale)) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
  }

  /// An item's contours with how sure the labeller was: "Money 55% · Home and logistics 41%" (a floor's or his own
  /// without a number). Each name with its number is kept on one line: a narrow card wraps only between them.
  public static func labels(_ i: ContourItems.Item) -> String {
    i.contours.map { l in
      let pair = l.by == "model" ? l.conf.map { l.name + " " + percent($0) } ?? l.name : l.name
      return pair.replacingOccurrences(of: " ", with: "\u{00A0}")
    }.joined(separator: "\u{00A0}· ")
  }

  /// A share or a confidence as a whole percentage, the same on every device ("55%"): one formatter for the Mac and the
  /// iPhone, whatever the device's region would put between the number and the sign.
  public static func percent(_ v: Double) -> String { "\(Int((max(0, min(1, v)) * 100).rounded()))%" }

  /// A statement's line under it: its contours, and when it was last changed in this device's zone.
  public static func statementLine(_ s: Statements.Statement, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent,
                                   locale: Locale = .autoupdatingCurrent) -> String {
    [s.line, s.updated.map { When.unbreakable(When.clock($0, now: now, calendar: calendar, locale: locale)) } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
