import Foundation

// Memory ▸ Contours (circles phase 1; docs/API.md "Contours" in jagajaga/suslik): the owner's own sensitivity labels on
// his memory. Every word these screens show is the server's (`title`, `text`, `empty`, `line`, `label`, `words`): the
// apps format only the numbers that come as fields and the times beside them (unix seconds, in the device's zone). A
// field missing from an answer is empty here, never the app's own words.

/// The flat map of button and label texts a contours answer carries (`save`, `cancel`, `rename`, `needsServer`, …):
/// a screen shows the key's text and never its own. A key the server did not send is "" (the control then shows its
/// symbol only).
public struct ContourWords: Equatable, Sendable, Codable {
  public var map: [String: String]
  public init(_ map: [String: String] = [:]) { self.map = map }
  init(_ j: J) { map = j.object.compactMapValues(\.str) }

  public subscript(_ key: String) -> String { map[key] ?? "" }

  /// [other]'s words over these (a newer answer's keys win; the ones it lacks stay).
  public func merging(_ other: ContourWords) -> ContourWords { ContourWords(map.merging(other.map) { _, new in new }) }

  /// The keys these screens read (docs/API.md lists the first of them; the report to the server names the rest).
  public static let keys = ["save", "cancel", "rename", "merge", "split", "delete", "right", "moveTo", "also", "quote", "unquote",
                            "addContour", "name", "description", "needsServer", "confirm", "add", "edit", "search", "pending",
                            "neverOut", "quotableOk", "byFloor", "byModel", "byOwner", "statement"]
}

/// One of his contours, as the page lists it.
public struct Contour: Equatable, Sendable, Codable, Identifiable, Hashable {
  public struct Flag: Equatable, Sendable, Codable, Identifiable, Hashable {
    public var id: String
    public var label: String
    public var on: Bool
    public var help: String
    public init(id: String, label: String, on: Bool, help: String = "") { self.id = id; self.label = label; self.on = on; self.help = help }
  }

  /// The share of its items labelled by a source's floor, by the model and by him (0…1 each).
  public struct Shares: Equatable, Sendable, Codable, Hashable {
    public var floor: Double
    public var model: Double
    public var owner: Double
  }

  public var id: String
  public var name: String
  public var description: String
  public var version: Int
  public var items: Int
  public var queue: Int
  public var shares: Shares?
  public var line: String
  public var flags: [Flag]
  public var badges: [String]

  public init(id: String, name: String, description: String = "", version: Int = 1, items: Int = 0, queue: Int = 0, shares: Shares? = nil,
              line: String = "", flags: [Flag] = [], badges: [String] = []) {
    self.id = id; self.name = name; self.description = description; self.version = version; self.items = items; self.queue = queue
    self.shares = shares; self.line = line; self.flags = flags; self.badges = badges
  }

  init(_ j: J) {
    id = j["id"].string
    name = j["name"].string
    description = j["description"].string
    version = j["version"].int ?? 0
    items = j["items"].int ?? 0
    queue = j["queue"].int ?? 0
    let s = j["shares"]
    shares = s.exists ? Shares(floor: s["floor"].double ?? 0, model: s["model"].double ?? 0, owner: s["owner"].double ?? 0) : nil
    line = j["line"].string
    flags = j["flags"].array.compactMap { f in
      f["id"].str.map { Flag(id: $0, label: f["label"].string, on: f["on"].bool ?? false, help: f["help"].string) }
    }
    badges = j["badges"].array.compactMap(\.str)
  }

  public func flag(_ id: String) -> Flag? { flags.first { $0.id == id } }
  /// Facts of it may be marked "May be quoted".
  public var quotable: Bool { flag(ContourFlag.quotableOk)?.on == true }
}

/// The two flags' ids, as the server names them.
public enum ContourFlag {
  public static let neverOut = "never_out"
  public static let quotableOk = "quotable_ok"
}

/// GET /api/v1/contours: the page.
public struct ContoursPage: Equatable, Sendable, Codable {
  /// What the first run shows (§15.1 steps 1, 6–8); a state this app does not know is drawn as `ready`, its list.
  public enum State: String, Sendable, Codable, CaseIterable { case start, proposing, proposal, floors, labelling, ready }

  public struct Banner: Equatable, Sendable, Codable { public var text: String; public var warning: Bool }
  public struct Estimate: Equatable, Sendable, Codable { public var items: Int; public var seconds: Double; public var usd: Double; public var text: String }
  public struct Progress: Equatable, Sendable, Codable {
    public var done: Int; public var total: Int; public var text: String
    /// 0…1, nil when nothing is counted yet.
    public var fraction: Double? { total > 0 ? min(1, max(0, Double(done) / Double(total))) : nil }
  }
  public struct Action: Equatable, Sendable, Codable { public var id: String; public var label: String }
  public struct Unsorted: Equatable, Sendable, Codable { public var items: Int; public var queue: Int; public var name: String; public var line: String }
  public struct Link: Equatable, Sendable, Codable, Identifiable { public var id: String; public var title: String; public var line: String }
  public struct Cost: Equatable, Sendable, Codable { public var usd: Double; public var text: String }

  public var state: State
  public var title: String
  public var text: String
  public var banner: Banner?
  public var estimate: Estimate?
  public var progress: Progress?
  public var action: Action?
  public var contours: [Contour]
  public var unsorted: Unsorted?
  public var links: [Link]
  public var cost: Cost?
  public var words: ContourWords
  public var updated: Date?

  public init(state: State, title: String = "", text: String = "", banner: Banner? = nil, estimate: Estimate? = nil, progress: Progress? = nil,
              action: Action? = nil, contours: [Contour] = [], unsorted: Unsorted? = nil, links: [Link] = [], cost: Cost? = nil,
              words: ContourWords = ContourWords(), updated: Date? = nil) {
    self.state = state; self.title = title; self.text = text; self.banner = banner; self.estimate = estimate; self.progress = progress
    self.action = action; self.contours = contours; self.unsorted = unsorted; self.links = links; self.cost = cost; self.words = words
    self.updated = updated
  }

  init(_ j: J) {
    state = j["state"].str.flatMap(State.init(rawValue:)) ?? .ready
    title = j["title"].string
    text = j["text"].string
    banner = j["banner"]["text"].str.map { Banner(text: $0, warning: j["banner"]["tone"].str == "warning") }
    let e = j["estimate"]
    estimate = e.exists ? Estimate(items: e["items"].int ?? 0, seconds: e["seconds"].double ?? 0, usd: e["usd"].double ?? 0, text: e["text"].string) : nil
    let p = j["progress"]
    progress = p.exists ? Progress(done: p["done"].int ?? 0, total: p["total"].int ?? 0, text: p["text"].string) : nil
    action = j["action"]["id"].str.map { Action(id: $0, label: j["action"]["label"].string) }
    contours = j["contours"].array.map(Contour.init).filter { !$0.id.isEmpty }
    let u = j["unsorted"]
    unsorted = u.exists ? Unsorted(items: u["items"].int ?? 0, queue: u["queue"].int ?? 0, name: u["name"].string, line: u["line"].string) : nil
    links = j["links"].array.compactMap { l in l["id"].str.map { Link(id: $0, title: l["title"].string, line: l["line"].string) } }
    let c = j["cost"]
    cost = c["text"].str.map { Cost(usd: c["usd"].double ?? 0, text: $0) }
    words = ContourWords(j["words"])
    updated = j["updated"].double.map { Date(timeIntervalSince1970: $0) }
  }

  public static func parse(_ d: Data) throws -> ContoursPage { ContoursPage(try J.parse(d)) }

  public subscript(id id: String) -> Contour? { contours.first { $0.id == id } }
  public func link(_ id: String) -> Link? { links.first { $0.id == id } }

  /// The page with [c] in its place (a 409's contour as it is now, a change drawn before the server has it).
  public func replacing(_ c: Contour) -> ContoursPage {
    var p = self
    if let i = p.contours.firstIndex(where: { $0.id == c.id }) { p.contours[i] = c }
    return p
  }
}

/// GET /api/v1/contours/proposals: the starter set the model proposed.
public struct ContourProposal: Equatable, Sendable, Codable {
  public enum State: String, Sendable, Codable { case none, working, ready, failed }
  public struct Suggestion: Equatable, Sendable, Codable { public var on: Bool; public var reason: String }
  public struct Item: Equatable, Sendable, Codable, Identifiable {
    public var key: String
    public var name: String
    public var description: String
    public var neverOut: Suggestion
    public var quotableOk: Suggestion
    public var id: String { key }
  }

  public var state: State
  public var title: String
  public var text: String
  public var error: String?
  public var contours: [Item]
  public var words: ContourWords
  public var made: Date?

  init(_ j: J) {
    state = j["state"].str.flatMap(State.init(rawValue:)) ?? .none
    title = j["title"].string
    text = j["text"].string
    error = j["error"].str
    func suggestion(_ s: J) -> Suggestion { Suggestion(on: s["on"].bool ?? false, reason: s["reason"].string) }
    contours = j["contours"].array.enumerated().map { i, c in
      Item(key: c["key"].str ?? "p\(i + 1)", name: c["name"].string, description: c["description"].string,
           neverOut: suggestion(c["never_out"]), quotableOk: suggestion(c["quotable_ok"]))
    }
    words = ContourWords(j["words"])
    made = j["made"].double.map { Date(timeIntervalSince1970: $0) }
  }

  public static func parse(_ d: Data) throws -> ContourProposal { ContourProposal(try J.parse(d)) }
}

/// One contour of the list he saves (the proposal as he edited it, or a contour he adds later): POST /api/v1/contours.
public struct ContourDraft: Equatable, Sendable, Codable, Identifiable {
  public var id: String
  public var name: String
  public var description: String
  public var neverOut: Bool
  public var quotableOk: Bool
  /// The proposal's reasons for each flag (shown beside it), when it came from the proposal.
  public var neverOutReason: String
  public var quotableOkReason: String

  public init(id: String = UUID().uuidString, name: String = "", description: String = "", neverOut: Bool = false, quotableOk: Bool = false,
              neverOutReason: String = "", quotableOkReason: String = "") {
    self.id = id; self.name = name; self.description = description; self.neverOut = neverOut; self.quotableOk = quotableOk
    self.neverOutReason = neverOutReason; self.quotableOkReason = quotableOkReason
  }

  /// A proposed contour as he first sees it: its `never_out` as proposed, `quotable_ok` off whatever the proposal says
  /// (docs/API.md: it is never on unless he turns it on; the proposal's value is a suggestion shown with its reason).
  public init(_ p: ContourProposal.Item) {
    self.init(id: p.key, name: p.name, description: p.description, neverOut: p.neverOut.on, quotableOk: false,
              neverOutReason: p.neverOut.reason, quotableOkReason: p.quotableOk.reason)
  }

  var body: [String: Any] {
    ["name": name.trimmingCharacters(in: .whitespacesAndNewlines), "description": description.trimmingCharacters(in: .whitespacesAndNewlines),
     "never_out": neverOut, "quotable_ok": quotableOk]
  }

  /// A name to save: not blank (the server says why for the rest: too long, the same name twice).
  public var named: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// POST /api/v1/contours/preview: what a change will cost before he confirms it.
public struct ContourPreview: Equatable, Sendable, Codable {
  public var items: Int
  public var seconds: Double
  public var usd: Double
  public var text: String
  public var confirm: String
  public var narrows: [String]

  init(_ j: J) {
    items = j["items"].int ?? 0
    seconds = j["seconds"].double ?? 0
    usd = j["usd"].double ?? 0
    text = j["text"].string
    confirm = j["confirm"].string
    narrows = j["narrows"].array.compactMap(\.str)
  }

  public init(items: Int = 0, seconds: Double = 0, usd: Double = 0, text: String, confirm: String, narrows: [String] = []) {
    self.items = items; self.seconds = seconds; self.usd = usd; self.text = text; self.confirm = confirm; self.narrows = narrows
  }

  public static func parse(_ d: Data) throws -> ContourPreview { ContourPreview(try J.parse(d)) }
}

/// The changes a preview is asked for (`op`), with what each sends.
public enum ContourChange: Equatable, Sendable {
  case describe(Contour, String)
  case merge(Contour, into: Contour)
  case split(Contour, ContourDraft, ContourDraft)
  case delete(Contour)
  case add(ContourDraft)

  public var op: String {
    switch self {
    case .describe: "describe"
    case .merge: "merge"
    case .split: "split"
    case .delete: "delete"
    case .add: "add"
    }
  }

  /// POST /api/v1/contours/preview's body: the op, the contour, and where it goes (merge: the contour it goes into;
  /// split: the two new ones).
  var previewBody: [String: Any] {
    switch self {
    case .describe(let c, _), .delete(let c): ["op": op, "id": c.id]
    case .merge(let a, let b): ["op": op, "id": a.id, "into": b.id]
    case .split(let c, let a, let b):
      ["op": op, "id": c.id, "into": [["name": a.name, "description": a.description], ["name": b.name, "description": b.description]]]
    case .add: ["op": op]
    }
  }
}

/// GET /api/v1/contours/floors: where things come from.
public struct ContourFloors: Equatable, Sendable, Codable {
  public struct Source: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var label: String
    public var items: Int
    public var others: Bool
    public var floor: [String]
    public var suggested: [String]
    public var reason: String?
    public var confirmed: Bool
    public var line: String
    /// What his choice starts from: the floor he confirmed, else the suggestion.
    public var start: [String] { confirmed ? floor : suggested }
  }
  public struct Name: Equatable, Sendable, Codable, Identifiable, Hashable { public var id: String; public var name: String }

  public var title: String
  public var text: String
  public var words: ContourWords
  public var sources: [Source]
  public var contours: [Name]

  init(_ j: J) {
    title = j["title"].string
    text = j["text"].string
    words = ContourWords(j["words"])
    sources = j["sources"].array.compactMap { s in
      s["id"].str.map {
        Source(id: $0, label: s["label"].str ?? $0, items: s["items"].int ?? 0, others: s["others"].bool ?? false,
               floor: s["floor"].array.compactMap(\.str), suggested: s["suggested"].array.compactMap(\.str), reason: s["reason"].str,
               confirmed: s["confirmed"].bool ?? false, line: s["line"].string)
      }
    }
    contours = Self.names(j["contours"])
  }

  static func names(_ j: J) -> [Name] { j.array.compactMap { c in c["id"].str.map { Name(id: $0, name: c["name"].string) } } }

  public static func parse(_ d: Data) throws -> ContourFloors { ContourFloors(try J.parse(d)) }
}

/// GET /api/v1/contours/:id/review and …/search: items of one contour (or of none: "unsorted").
public struct ContourItems: Equatable, Sendable, Codable {
  public struct Label: Equatable, Sendable, Codable, Hashable { public var id: String; public var name: String; public var conf: Double?; public var by: String }
  public struct Quote: Equatable, Sendable, Codable { public var on: Bool; public var can: Bool; public var why: String? }
  public struct Item: Equatable, Sendable, Codable, Identifiable {
    public var ref: String
    public var kind: String
    public var sha256: String
    public var text: String
    public var source: String
    public var at: Date?
    public var contours: [Label]
    public var why: String
    public var whyText: String
    public var notes: [String]
    public var quote: Quote?
    public var id: String { ref }
  }

  public var contour: ContoursPage.Link?
  public var contourId: String
  public var quotableOk: Bool
  public var title: String
  public var text: String
  public var empty: String
  public var items: [Item]
  public var more: Bool
  public var words: ContourWords

  init(_ j: J) {
    contourId = j["contour"]["id"].string
    quotableOk = j["contour"]["quotable_ok"].bool ?? false
    contour = j["contour"]["id"].str.map { ContoursPage.Link(id: $0, title: j["contour"]["name"].string, line: "") }
    title = j["title"].string
    text = j["text"].string
    empty = j["empty"].string
    items = j["items"].array.compactMap { i in
      guard let ref = i["ref"].str else { return nil }
      let q = i["quote"]
      return Item(ref: ref, kind: i["kind"].str ?? (ref.hasPrefix("episode:") ? "episode" : "edge"), sha256: i["sha256"].string, text: i["text"].string,
                  source: i["source"].string, at: i["at"].double.map { Date(timeIntervalSince1970: $0) },
                  contours: i["contours"].array.compactMap { c in
                    c["id"].str.map { Label(id: $0, name: c["name"].string, conf: c["conf"].double, by: c["by"].string) }
                  },
                  why: i["why"].string, whyText: i["whyText"].string, notes: i["notes"].array.compactMap(\.str),
                  quote: q.exists ? Quote(on: q["on"].bool ?? false, can: q["can"].bool ?? false, why: q["why"].str) : nil)
    }
    more = j["more"].bool ?? false
    words = ContourWords(j["words"])
  }

  public static func parse(_ d: Data) throws -> ContourItems { ContourItems(try J.parse(d)) }
}

/// What he answers for an item: "right", "move", "also" (the review's answers) or "quote", "unquote" (a mark).
public enum ContourAnswer: String, Sendable, Codable, CaseIterable {
  case right, move, also, quote, unquote
  /// One of the review's answers: the item leaves the queue at once.
  public var answers: Bool { self == .right || self == .move || self == .also }
}

/// POST /api/v1/contours/labels' answer.
public struct ContourLabelResult: Equatable, Sendable {
  public struct Refusal: Equatable, Sendable { public var ref: String; public var why: String }
  public var done: Int
  public var stale: [String]
  public var refused: [Refusal]

  init(_ j: J) {
    done = j["done"].int ?? 0
    stale = j["stale"].array.compactMap(\.str)
    refused = j["refused"].array.compactMap { r in r["ref"].str.map { Refusal(ref: $0, why: r["why"].string) } }
  }

  public static func parse(_ d: Data) throws -> ContourLabelResult { ContourLabelResult(try J.parse(d)) }
}

/// GET /api/v1/statements: things people may know about him.
public struct Statements: Equatable, Sendable, Codable {
  public struct Statement: Equatable, Sendable, Codable, Identifiable {
    public var id: String
    public var text: String
    public var contours: [String]
    public var line: String
    public var updated: Date?
    public init(id: String, text: String, contours: [String], line: String = "", updated: Date? = nil) {
      self.id = id; self.text = text; self.contours = contours; self.line = line; self.updated = updated
    }
  }

  public var title: String
  public var text: String
  public var empty: String
  public var words: ContourWords
  public var contours: [ContourFloors.Name]
  public var statements: [Statement]

  init(_ j: J) {
    title = j["title"].string
    text = j["text"].string
    empty = j["empty"].string
    words = ContourWords(j["words"])
    contours = ContourFloors.names(j["contours"])
    statements = j["statements"].array.compactMap { s in
      s["id"].str.map {
        Statement(id: $0, text: s["text"].string, contours: s["contours"].array.compactMap(\.str), line: s["line"].string,
                  updated: s["updated"].double.map { Date(timeIntervalSince1970: $0) })
      }
    }
  }

  public static func parse(_ d: Data) throws -> Statements { Statements(try J.parse(d)) }

  /// The contours' names of [ids], in the list's order (what a statement written here says until the server's `line`).
  public func names(_ ids: [String]) -> String {
    contours.filter { ids.contains($0.id) }.map(\.name).joined(separator: ", ")
  }
}

// MARK: - the routes

public extension SectionsBackend {
  /// GET /api/v1/contours: nil on a server without circles (404), for an account that is not the owner (403) and where
  /// the gateway has no such route (501): the apps then show no Contours entry.
  func contours() async throws -> ContoursPage? {
    do { return try ContoursPage.parse(try await sectionsData("GET", "api/v1/contours", query: [], body: nil)) }
    catch let e as GatewayError where [403, 404, 501].contains(e.status) { return nil }
  }

  func contourProposal() async throws -> ContourProposal {
    try ContourProposal.parse(try await sectionsData("GET", "api/v1/contours/proposals", query: [], body: nil))
  }

  /// POST /api/v1/contours/proposals: asks the host for a fresh proposal; the page (state "proposing").
  func proposeContours() async throws -> ContoursPage {
    try ContoursPage.parse(try await sectionsData("POST", "api/v1/contours/proposals", query: [], body: JSONBody.data([:])))
  }

  /// POST /api/v1/contours: the list he saves (the proposal as edited, or one contour added later).
  func saveContours(_ list: [ContourDraft]) async throws -> ContoursPage {
    try ContoursPage.parse(try await sectionsData("POST", "api/v1/contours", query: [], body: JSONBody.data(["contours": list.map(\.body)])))
  }

  func previewContour(_ change: ContourChange) async throws -> ContourPreview {
    try ContourPreview.parse(try await sectionsData("POST", "api/v1/contours/preview", query: [], body: JSONBody.data(change.previewBody)))
  }

  func contourFloors() async throws -> ContourFloors {
    try ContourFloors.parse(try await sectionsData("GET", "api/v1/contours/floors", query: [], body: nil))
  }

  /// The review queue of [id] (a contour, or "unsorted").
  func contourReview(_ id: String) async throws -> ContourItems {
    try ContourItems.parse(try await sectionsData("GET", "api/v1/contours/\(GraphQuery.seg(id))/review", query: [], body: nil))
  }

  /// [id]'s facts matching [q] (at least 2 characters), for "Find items to quote".
  func contourSearch(_ id: String, _ q: String) async throws -> ContourItems {
    try ContourItems.parse(try await sectionsData("GET", "api/v1/contours/\(GraphQuery.seg(id))/search", query: [URLQueryItem(name: "q", value: q)], body: nil))
  }

  func statements() async throws -> Statements {
    try Statements.parse(try await sectionsData("GET", "api/v1/statements", query: [], body: nil))
  }
}
