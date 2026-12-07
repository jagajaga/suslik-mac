import Foundation

// feature: graphs
// The Graphs section's answers (gateway src/graphs.js, built by graph-tools; contract: the
// gateway's docs/API.md "Graphs"). Read leniently with `J`, as every other section: a missing field is a default, never a failure, so a newer
// server never breaks this app.

/// Where something was said: a chat, an email thread, a group, the recorded meetings.
public struct GraphPlace: Hashable, Sendable {
  public var ns: String
  /// chat | email | group | meetings | assistant | other
  public var kind: String
  public var name: String?
  /// The person whose own chat or thread it is.
  public var person: String?
  public init(ns: String, kind: String, name: String? = nil, person: String? = nil) { self.ns = ns; self.kind = kind; self.name = name; self.person = person }
  init(_ j: J) { ns = j["ns"].string; kind = j["kind"].str ?? "other"; name = j["name"].str; person = j["person"].str }
}

/// A point in -1...1 (the server's pins: the centre, the left, the right).
public struct GraphPoint: Hashable, Sendable {
  public var x: Double
  public var y: Double
  public init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
}

public struct GraphNode: Hashable, Sendable, Identifiable {
  public enum Kind: String, Sendable { case you, person, place, meeting, topic }
  public struct Meta: Hashable, Sendable {
    public var circle: Int?
    public var ties: Int?
    public var betweenness: Double?
    public var meetings: Int?
    /// "YYYY-MM-DD" (a meeting's day).
    public var date: String?
    public var recordingId: String?
    /// Every circle they are in (the first is `circle`): in two or more, they sit between them.
    public var circles: [Int]
    /// Circles (2026-11-19 late): 0...1, how much they matter to him (tie, centrality, recency).
    public var importance: Double?
    /// Circles: the newest contact with them, "YYYY-MM-DD".
    public var last: String?
    /// Circles: one of a circle's two leads (shown at every zoom).
    public var lead: Bool
    public init(circle: Int? = nil, ties: Int? = nil, betweenness: Double? = nil, meetings: Int? = nil, date: String? = nil, recordingId: String? = nil,
                circles: [Int] = [], importance: Double? = nil, last: String? = nil, lead: Bool = false) {
      self.circle = circle; self.ties = ties; self.betweenness = betweenness; self.meetings = meetings; self.date = date; self.recordingId = recordingId
      self.circles = circles.isEmpty ? circle.map { [$0] } ?? [] : circles
      self.importance = importance; self.last = last; self.lead = lead
    }
  }

  public var id: String
  public var kind: Kind
  /// Short, for drawing (≤ 24 characters).
  public var label: String
  /// The full name, or a meeting's title.
  public var name: String
  /// The colour slot 0...7, -1 for grey.
  public var group: Int
  /// 0...1: how big it is drawn.
  public var weight: Double
  public var subtitle: String?
  public var detail: String?
  /// suslik://person/<p_…> or suslik://meeting/<recording id>.
  public var link: String?
  /// The subject(s) of the answer: always labelled.
  public var focus: Bool
  public var pin: GraphPoint?
  public var flags: Set<String>
  public var place: GraphPlace?
  public var meta: Meta
  /// Why it is here: what ties it to the answer's subject(s), or puts it in its circles.
  public var evidence: [GraphEvidence]
  /// Circles: reveal priority 0...1 (1 first): the app shows people in this order as he zooms in. nil: not ranked.
  public var rank: Double?

  public init(id: String, kind: Kind, label: String, name: String? = nil, group: Int = -1, weight: Double = 0.5, subtitle: String? = nil,
              detail: String? = nil, link: String? = nil, focus: Bool = false, pin: GraphPoint? = nil, flags: Set<String> = [],
              place: GraphPlace? = nil, meta: Meta = Meta(), evidence: [GraphEvidence] = [], rank: Double? = nil) {
    self.id = id; self.kind = kind; self.label = label; self.name = name ?? label; self.group = group; self.weight = weight
    self.subtitle = subtitle; self.detail = detail; self.link = link; self.focus = focus; self.pin = pin; self.flags = flags
    self.place = place; self.meta = meta; self.evidence = evidence; self.rank = rank
  }

  init(_ j: J) {
    id = j["id"].string
    kind = Kind(rawValue: j["kind"].string) ?? .person
    let name = j["name"].str ?? j["label"].str ?? j["id"].string
    label = j["label"].str ?? name
    self.name = name
    group = j["group"].int ?? -1
    weight = min(1, max(0, j["weight"].double ?? 0.5))
    subtitle = j["subtitle"].str
    detail = j["detail"].str
    link = j["link"].str
    focus = j["focus"].bool ?? false
    let p = j["pin"].array.compactMap(\.double)
    pin = p.count == 2 ? GraphPoint(p[0], p[1]) : nil
    flags = Set(j["flags"].array.compactMap(\.str))
    place = j["place"].exists ? GraphPlace(j["place"]) : nil
    let m = j["meta"]
    meta = Meta(circle: m["circle"].int, ties: m["ties"].int, betweenness: m["betweenness"].double, meetings: m["meetings"].int,
                date: m["date"].str, recordingId: m["recordingId"].str, circles: m["circles"].array.compactMap(\.int),
                importance: m["importance"].double.map { min(1, max(0, $0)) }, last: m["last"].str, lead: m["lead"].bool ?? false)
    evidence = j["evidence"].array.map(GraphEvidence.init)
    rank = j["rank"].double.map { min(1, max(0, $0)) }
  }

  public var isBridge: Bool { flags.contains("bridge") }
  public var isMutual: Bool { flags.contains("mutual") }
  public var isChain: Bool { flags.contains("chain") }
  public var isIndirect: Bool { flags.contains("indirect") }
  /// The registry id of the person this node is (a person, you), or whose own chat a place is.
  public var personId: String? {
    switch kind {
    case .person, .you: id.hasPrefix("p_") ? id : nil
    case .place: place?.person
    default: nil
    }
  }
}

/// One concrete thing behind a tie, a circle or a dot (spec §5 "Evidence"): a direct chat, a small group both are in,
/// a meeting both attended (strong), or being named together in a meeting, a fact or a chat (weak). An older server
/// sends only `kind`, `count` and `place`; its strength is then told from the kind.
public struct GraphEvidence: Hashable, Sendable {
  /// One instance of it: a meeting, a fact, a message day.
  public struct Item: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// "YYYY-MM-DD".
    public var date: String?
    public var link: String?
    public init(id: String, title: String, date: String? = nil, link: String? = nil) { self.id = id; self.title = title; self.date = date; self.link = link }
    init(_ j: J) { id = j["id"].str ?? j["title"].string; title = j["title"].str ?? j["id"].string; date = j["date"].str; link = j["link"].str }
  }

  /// dm | email | group | attended | org | meeting | fact | mention
  public var kind: String
  public var count: Int
  public var place: GraphPlace?
  /// strong: they talk (a direct chat, a small group, a meeting they both attended); weak: only named together.
  public var strong: Bool
  /// The thing's own id: a namespace, a recording id, a fact's uuid.
  public var id: String?
  /// "Chat with Jaan", a group's title, a meeting's title, a fact's sentence.
  public var title: String?
  /// "YYYY-MM-DD": the newest (and the first).
  public var date: String?
  public var first: String?
  /// suslik://meeting/…, suslik://person/…, tg://…, https://t.me/…
  public var link: String?
  /// A group's size.
  public var members: Int?
  public var items: [Item]

  public init(kind: String, count: Int = 1, place: GraphPlace? = nil, strong: Bool? = nil, id: String? = nil, title: String? = nil, date: String? = nil,
              first: String? = nil, link: String? = nil, members: Int? = nil, items: [Item] = []) {
    self.kind = kind; self.count = count; self.place = place; self.strong = strong ?? GraphEvidence.strongKinds.contains(kind); self.id = id
    self.title = title; self.date = date; self.first = first; self.link = link; self.members = members; self.items = items
  }

  init(_ e: J) {
    kind = e["kind"].str ?? "fact"
    count = e["count"].int ?? 1
    place = e["place"].exists ? GraphPlace(e["place"]) : nil
    strong = e["strength"].str.map { $0 == "strong" } ?? GraphEvidence.strongKinds.contains(kind)
    id = e["id"].str
    title = e["title"].str
    date = e["date"].str
    first = e["first"].str
    link = e["link"].str
    members = e["members"].int
    items = e["items"].array.map(Item.init)
  }

  /// The kinds that mean they actually talk (an older server's answer has no `strength`).
  public static let strongKinds: Set<String> = ["dm", "email", "attended", "org"]
}

public struct GraphEdge: Hashable, Sendable, Identifiable {
  public typealias Evidence = GraphEvidence
  public var source: String
  public var target: String
  /// 0...1, log-scaled to the strongest.
  public var weight: Double
  public var kinds: [String]
  /// English: the app builds its own line from `evidence` where it can.
  public var detail: String?
  public var evidence: [Evidence]
  /// Anything strong behind it (`strength: "strong"`); an older server's tie counts as strong unless all its evidence
  /// is weak.
  public var strong: Bool
  /// Circles: the two people's own circles differ (drawn in the link colour, at every zoom).
  public var bridge: Bool
  /// Circles: the lower rank of its two ends (it shows once both do).
  public var rank: Double?
  public var id: String { source + "→" + target }

  public init(source: String, target: String, weight: Double = 0.5, kinds: [String] = [], detail: String? = nil, evidence: [Evidence] = [],
              strong: Bool? = nil, bridge: Bool = false, rank: Double? = nil) {
    self.source = source; self.target = target; self.weight = weight; self.kinds = kinds; self.detail = detail; self.evidence = evidence
    self.strong = strong ?? (evidence.isEmpty || evidence.contains(where: \.strong))
    self.bridge = bridge; self.rank = rank
  }

  init(_ j: J) {
    source = j["source"].string
    target = j["target"].string
    weight = min(1, max(0, j["weight"].double ?? 0.5))
    kinds = j["kinds"].array.compactMap(\.str)
    detail = j["detail"].str
    evidence = j["evidence"].array.map(Evidence.init)
    // An answer from before the evidence ladder says nothing of strength: its ties are drawn as they always were.
    let rated = j["strength"].exists || j["evidence"].array.contains { $0["strength"].exists }
    strong = j["strength"].str.map { $0 == "strong" } ?? (!rated || evidence.contains(where: \.strong))
    bridge = j["bridge"].bool ?? false
    rank = j["rank"].double
  }

  public func touches(_ id: String) -> Bool { source == id || target == id }
  public func other(_ id: String) -> String { source == id ? target : source }
}

/// One entry of the legend: a circle (network, person), or what a colour means (path, meetings).
public struct GraphGroup: Hashable, Sendable, Identifiable {
  public var id: Int
  public var label: String
  /// The colour slot 0...7, -1 for grey.
  public var color: Int
  public var size: Int?
  public var shown: Int?
  public var places: [GraphPlace]
  public var top: [String]
  public var circle: Int?
  /// What the circle is (the contexts answer): group | meetings | org; nil in an older answer.
  public var kind: String?
  /// Where it comes from: the group chat, the meetings, the organisation's own page.
  public var link: String?
  /// What makes it a circle: the chat, the meetings (with their dates and links).
  public var evidence: [GraphEvidence]

  /// A chat or series folded into a circle, and why: workplace | same | overlap | event | unnamed | series | same people.
  public struct Merged: Hashable, Sendable {
    public var title: String
    public var kind: String?
    public var reason: String
    public var members: Int?
    public init(title: String, kind: String? = nil, reason: String, members: Int? = nil) { self.title = title; self.kind = kind; self.reason = reason; self.members = members }
    init(_ j: J) { title = j["title"].string; kind = j["kind"].str; reason = j["reason"].str ?? ""; members = j["members"].int }
  }

  // Circles (2026-11-19 late; worlds of people, ranked, with their ties and names):
  /// Its lasting id (its anchor place): what a rename is keyed by. nil: an older answer (no rename).
  public var key: String?
  /// The anchor place's raw title ("year2030@riverside.example"): a subtitle under the name.
  public var title: String?
  /// The heading made from the place ("Riverside High · class of 2030").
  public var placeLabel: String?
  /// Where `label` comes from: owner (his own name) | generated (the model's) | place (the place's heading).
  public var nameSource: String?
  /// The model's name, also when his own wins.
  public var generatedName: String?
  /// Every member, most important first (ids beyond the answer's limit have no node).
  public var members: [String]
  /// Its two leads (shown at every zoom).
  public var leads: [String]
  public var merged: [Merged]
  /// The newest meetings two or more of its people took part in.
  public var meetings: [GraphThread.Meeting]
  /// Its newest activity, "YYYY-MM-DD".
  public var last: String?

  public init(id: Int, label: String, color: Int, size: Int? = nil, shown: Int? = nil, places: [GraphPlace] = [], top: [String] = [], circle: Int? = nil,
              kind: String? = nil, link: String? = nil, evidence: [GraphEvidence] = [], key: String? = nil, title: String? = nil, placeLabel: String? = nil,
              nameSource: String? = nil, generatedName: String? = nil, members: [String] = [], leads: [String] = [], merged: [Merged] = [],
              meetings: [GraphThread.Meeting] = [], last: String? = nil) {
    self.id = id; self.label = label; self.color = color; self.size = size; self.shown = shown; self.places = places; self.top = top; self.circle = circle
    self.kind = kind; self.link = link; self.evidence = evidence
    self.key = key; self.title = title; self.placeLabel = placeLabel; self.nameSource = nameSource; self.generatedName = generatedName
    self.members = members; self.leads = leads; self.merged = merged; self.meetings = meetings; self.last = last
  }

  /// The circle's own id (what nodes' `meta.circle` and `meta.circles` name).
  public var circleId: Int { circle ?? id }
  /// He can name it (the server gave it a lasting key).
  public var renamable: Bool { !(key ?? "").isEmpty }
  init(_ j: J) {
    id = j["id"].int ?? 0
    label = j["label"].string
    color = j["color"].int ?? -1
    size = j["size"].int
    shown = j["shown"].int
    places = j["places"].array.map(GraphPlace.init)
    top = j["top"].array.compactMap(\.str)
    circle = j["circle"].int
    kind = j["kind"].str
    link = j["link"].str
    evidence = j["evidence"].array.map(GraphEvidence.init)
    key = j["key"].str.flatMap { $0.isEmpty ? nil : $0 }
    title = j["title"].str
    placeLabel = j["placeLabel"].str
    nameSource = j["nameSource"].str
    generatedName = j["generatedName"].str
    members = j["members"].array.compactMap(\.str)
    leads = j["leads"].array.compactMap(\.str)
    merged = j["merged"].array.map(Merged.init).filter { !$0.title.isEmpty }
    meetings = j["meetings"].array.map(GraphThread.Meeting.init).filter { !$0.id.isEmpty }
    last = j["last"].str
  }
}

/// A circle's naming after a rename: the name shown now and where it comes from.
public struct GraphCircleName: Hashable, Sendable {
  public var key: String
  public var label: String
  /// owner | generated | place
  public var nameSource: String
  public var generatedName: String?
  public var placeLabel: String?
  public init(key: String, label: String, nameSource: String, generatedName: String? = nil, placeLabel: String? = nil) {
    self.key = key; self.label = label; self.nameSource = nameSource; self.generatedName = generatedName; self.placeLabel = placeLabel
  }
  init(_ j: J, key: String) {
    self.key = j["key"].str ?? key
    label = j["label"].str ?? ""
    nameSource = j["nameSource"].str ?? "place"
    generatedName = j["generatedName"].str
    placeLabel = j["placeLabel"].str
  }

  /// As the gateway takes it: at most this many characters.
  public static let maxLength = 40
  /// White space folded and trimmed; empty is nil (back to the generated name).
  public static func clean(_ name: String?) -> String? {
    let t = (name ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
    return t.isEmpty ? nil : t
  }
}

public extension GraphAnswer {
  /// The answer with a circle's new naming in place (his rename shows at once, before the next answer).
  func renamed(_ n: GraphCircleName) -> GraphAnswer {
    var a = self
    for i in a.groups.indices where a.groups[i].key == n.key {
      let label = n.label.isEmpty ? (n.generatedName ?? a.groups[i].generatedName ?? n.placeLabel ?? a.groups[i].placeLabel ?? a.groups[i].label) : n.label
      a.groups[i].label = label
      a.groups[i].nameSource = n.nameSource
      if let g = n.generatedName { a.groups[i].generatedName = g }
      if let p = n.placeLabel { a.groups[i].placeLabel = p }
    }
    return a
  }
}

/// A chat that is no circle, and why (the circles answer's `dropped`: "debug the db").
public struct GraphDropped: Hashable, Sendable {
  public var title: String
  public var kind: String?
  /// event | unnamed | fewer people
  public var reason: String
  public var members: Int?
  public init(title: String, kind: String? = nil, reason: String, members: Int? = nil) { self.title = title; self.kind = kind; self.reason = reason; self.members = members }
  init(_ j: J) { title = j["title"].string; kind = j["kind"].str; reason = j["reason"].str ?? ""; members = j["members"].int }
}

/// A person the answer is about (person, path), or one side of a pair.
public struct GraphRef: Hashable, Sendable {
  public var id: String
  public var name: String
  public var link: String?
  public init(id: String, name: String, link: String? = nil) { self.id = id; self.name = name; self.link = link }
  init(_ j: J) { id = j["id"].string; name = j["name"].str ?? j["id"].string; link = j["link"].str }
}

/// Network, person, path and meetings: the same shape.
public struct GraphAnswer: Hashable, Sendable {
  public struct PathSummary: Hashable, Sendable {
    /// They have a place of their own together (a chat, a thread, a group, a meeting).
    public var direct: Bool
    public var places: [GraphPlace]
    /// Mutual contacts, best first (ranked by the weaker of the two ties).
    public var mutual: [String]
    public var mutualTotal: Int
    /// The shortest chain of people when there is nothing direct or mutual.
    public var chain: [String]?
    /// What ties the two of them directly (a chat, a small group, a meeting both attended), with links.
    public var directEvidence: [GraphEvidence]
    /// People only named together with both of them (in a meeting, a fact): not contacts, not intros; listed apart,
    /// folded, never drawn.
    public var alsoMentioned: [Mention]
    public var alsoMentionedTotal: Int
    public init(direct: Bool, places: [GraphPlace], mutual: [String], mutualTotal: Int, chain: [String]?, directEvidence: [GraphEvidence] = [],
                alsoMentioned: [Mention] = [], alsoMentionedTotal: Int? = nil) {
      self.direct = direct; self.places = places; self.mutual = mutual; self.mutualTotal = mutualTotal; self.chain = chain
      self.directEvidence = directEvidence; self.alsoMentioned = alsoMentioned; self.alsoMentionedTotal = alsoMentionedTotal ?? alsoMentioned.count
    }
  }
  /// Someone named together with them, and where.
  public struct Mention: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var link: String?
    public var evidence: [GraphEvidence]
    public init(id: String, name: String, link: String? = nil, evidence: [GraphEvidence] = []) { self.id = id; self.name = name; self.link = link; self.evidence = evidence }
    init(_ j: J) { id = j["id"].string; name = j["name"].str ?? j["id"].string; link = j["link"].str; evidence = j["evidence"].array.map(GraphEvidence.init) }
  }
  public struct Bridge: Hashable, Sendable {
    public var id: String
    public var name: String
    public var score: Double
    public var circles: [Int]
    public init(id: String, name: String, score: Double, circles: [Int]) { self.id = id; self.name = name; self.score = score; self.circles = circles }
  }

  /// network | person | path | meetings
  public var view: String
  public var title: String
  public var nodes: [GraphNode]
  public var edges: [GraphEdge]
  public var groups: [GraphGroup]
  public var metrics: [String: Double]
  /// Of how many, how many are drawn.
  public var total: Int?
  public var shown: Int?
  public var subject: GraphRef?
  public var source: GraphRef?
  public var sourceIsYou: Bool
  public var summary: PathSummary?
  public var bridges: [Bridge]
  /// Why a person's network came back as the path view (tied only to him).
  public var note: String?
  public var cachedAt: String?
  /// An older copy, shown while a fresh one loads.
  public var stale: Bool
  /// Meetings: the storylines (meetings with the same people and topics, oldest first), and the meetings in none.
  public var threads: [GraphThread]
  public var loose: [GraphThread.Meeting]
  /// Network: circles are real contexts (a small group chat, a meeting series, an organisation), not detected clusters.
  public var contexts: Bool
  /// Circles: chats that are no circle, with why.
  public var dropped: [GraphDropped]

  public init(view: String, title: String, nodes: [GraphNode], edges: [GraphEdge], groups: [GraphGroup] = [], metrics: [String: Double] = [:],
              total: Int? = nil, shown: Int? = nil, subject: GraphRef? = nil, source: GraphRef? = nil, sourceIsYou: Bool = false,
              summary: PathSummary? = nil, bridges: [Bridge] = [], note: String? = nil, cachedAt: String? = nil, stale: Bool = false,
              threads: [GraphThread] = [], loose: [GraphThread.Meeting] = [], contexts: Bool = false, dropped: [GraphDropped] = []) {
    self.view = view; self.title = title; self.nodes = nodes; self.edges = edges; self.groups = groups; self.metrics = metrics
    self.total = total; self.shown = shown; self.subject = subject; self.source = source; self.sourceIsYou = sourceIsYou
    self.summary = summary; self.bridges = bridges; self.note = note; self.cachedAt = cachedAt; self.stale = stale
    self.threads = threads; self.loose = loose; self.contexts = contexts; self.dropped = dropped
  }

  public static func parse(_ data: Data) throws -> GraphAnswer { GraphAnswer(try J.parse(data)) }

  init(_ j: J) {
    view = j["view"].string
    title = j["title"].string
    var seen = Set<String>()
    // Ids once each (the first wins), and only edges whose ends are drawn: the canvas never meets a dangling id.
    nodes = j["nodes"].array.map(GraphNode.init).filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    edges = j["edges"].array.map(GraphEdge.init).filter { seen.contains($0.source) && seen.contains($0.target) && $0.source != $0.target }
    groups = j["groups"].array.map(GraphGroup.init)
    metrics = j["metrics"].object.compactMapValues(\.double)
    total = j["truncated"]["total"].int
    shown = j["truncated"]["shown"].int
    subject = j["subject"].exists ? GraphRef(j["subject"]) : nil
    source = j["source"].exists ? GraphRef(j["source"]) : nil
    sourceIsYou = j["source"]["you"].bool ?? false
    let s = j["summary"]
    summary = s.exists ? PathSummary(direct: s["direct"].bool ?? false, places: s["places"].array.map(GraphPlace.init), mutual: s["mutual"].array.compactMap(\.str),
                                     mutualTotal: s["mutualTotal"].int ?? 0, chain: s["chain"].exists ? s["chain"].array.compactMap(\.str) : nil,
                                     directEvidence: s["directEvidence"].array.map(GraphEvidence.init),
                                     alsoMentioned: s["alsoMentioned"].array.map(Mention.init), alsoMentionedTotal: s["alsoMentionedTotal"].int) : nil
    threads = j["threads"].array.map(GraphThread.init)
    loose = j["loose"].array.map(GraphThread.Meeting.init)
    contexts = j["layout"].str == "contexts"
    dropped = j["dropped"].array.map(GraphDropped.init).filter { !$0.title.isEmpty }
    bridges = j["bridges"].array.map { b in
      Bridge(id: b["id"].string, name: b["name"].string, score: b["score"].double ?? 0, circles: b["circles"].array.compactMap(\.int))
    }
    note = j["note"].str
    cachedAt = j["cachedAt"].str
    stale = j["stale"].bool ?? false
  }

  public func node(_ id: String) -> GraphNode? { nodes.first { $0.id == id } }

  // feature: graphs.circles.zoom
  /// The circles answer ranks its people for semantic zoom (2026-11-19 late): the app reveals them by rank.
  public var ranked: Bool { view == "network" && nodes.contains { $0.rank != nil } }

  /// Node ids in reveal order: by rank (highest first), a lead before others of the same rank, then weight, then id.
  public var revealOrder: [String] {
    nodes.filter { $0.kind != .you }.sorted { a, b in
      let ra = a.rank ?? -1, rb = b.rank ?? -1
      if ra != rb { return ra > rb }
      if a.meta.lead != b.meta.lead { return a.meta.lead }
      if a.weight != b.weight { return a.weight > b.weight }
      return a.id < b.id
    }.map(\.id)
  }

  /// The circle with id [c] (its `circle`, else its `id`).
  public func circle(_ c: Int) -> GraphGroup? { groups.first { $0.circleId == c } }

  /// A circle's people on the graph: its `members` (most important first), else whoever names it in `meta.circles`.
  public func members(of c: Int) -> [String] {
    let have = Set(nodes.map(\.id))
    if let g = circle(c), !g.members.isEmpty { return g.members.filter(have.contains) }
    return nodes.filter { $0.kind != .you && ($0.meta.circles.contains(c) || $0.meta.circle == c) }.map(\.id)
  }

  /// A circle's own people: those whose first circle it is (a workplace's region does not stretch over everyone who
  /// also works there).
  public func ownMembers(of c: Int) -> [String] {
    nodes.filter { $0.kind != .you && ($0.meta.circle ?? $0.meta.circles.first ?? $0.group) == c }.map(\.id)
  }
  public func edges(of id: String) -> [GraphEdge] { edges.filter { $0.touches(id) } }
  public func neighbours(of id: String) -> Set<String> { Set(edges(of: id).map { $0.other(id) }) }
  /// The legend entry a node belongs to: its circle (network, person) or its colour (path, meetings).
  public func group(of n: GraphNode) -> GraphGroup? {
    if let c = n.meta.circle, let g = groups.first(where: { ($0.circle ?? $0.id) == c }) { return g }
    return groups.first { $0.color == n.group && n.group >= 0 }
  }
}

// MARK: meetings' storylines

/// Meetings that belong together (the same people, the same subject, across languages: "topic 1" and
/// «тема 1» are one topic), oldest first: one row on the timeline.
public struct GraphThread: Hashable, Sendable, Identifiable {
  public struct Person: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var link: String?
    /// In how many of the thread's meetings.
    public var count: Int
    public init(id: String, name: String, link: String? = nil, count: Int = 1) { self.id = id; self.name = name; self.link = link; self.count = count }
    init(_ j: J) { id = j["id"].string; name = j["name"].str ?? j["id"].string; link = j["link"].str ?? (id.hasPrefix("p_") ? "suslik://person/\(id)" : nil); count = j["count"].int ?? 1 }
  }
  public struct Meeting: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    /// "YYYY-MM-DD".
    public var date: String
    /// "HH:MM": the meeting note's own wall-clock time (its `time:`, as it was lived; the payload has no zone or
    /// timestamp to move it into the reader's), shown through When.wallClock.
    public var time: String?
    /// suslik://meeting/<recording id>.
    public var link: String?
    /// Who attended (registry ids).
    public var people: [String]
    public var topics: [String]
    public init(id: String, title: String, date: String, time: String? = nil, link: String? = nil, people: [String] = [], topics: [String] = []) {
      self.id = id; self.title = title; self.date = date; self.time = time; self.link = link; self.people = people; self.topics = topics
    }
    init(_ j: J) {
      id = j["id"].string
      title = j["title"].str ?? j["name"].str ?? ""
      date = j["date"].str ?? ""
      time = j["time"].str
      link = j["link"].str ?? j["recordingId"].str.map { "suslik://meeting/\($0)" }
      people = j["people"].array.compactMap(\.str)
      topics = j["topics"].array.compactMap(\.str)
    }
  }

  public var id: String
  public var title: String
  /// Its subjects, merged across languages (shown as tags).
  public var topics: [String]
  /// Who attended, the most present first.
  public var people: [Person]
  /// Oldest first.
  public var meetings: [Meeting]

  public init(id: String, title: String, topics: [String] = [], people: [Person] = [], meetings: [Meeting]) {
    self.id = id; self.title = title; self.topics = topics; self.people = people; self.meetings = meetings.sorted { ($0.date, $0.time ?? "") < ($1.date, $1.time ?? "") }
  }
  init(_ j: J) {
    self.init(id: j["id"].string, title: j["title"].str ?? "", topics: j["topics"].array.compactMap(\.str), people: j["people"].array.map(Person.init),
              meetings: j["meetings"].array.map(Meeting.init))
  }

  public var first: String? { meetings.first?.date }
  public var last: String? { meetings.last?.date }
}

// MARK: pulse

/// Who is new in his life and who he dropped: lists, not a graph.
public struct PulseAnswer: Hashable, Sendable {
  public struct Item: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var link: String?
    /// Active days in each month of `PulseAnswer.months`.
    public var months: [Int]
    public var recentPerMonth: Double
    public var beforePerMonth: Double
    /// Active days in the last 14 days of the source's data.
    public var lately: Int
    /// "YYYY-MM-DD".
    public var last: String?
    public var first: String?
    public var sources: [String: Int]
    /// English: "7.0 active days a month before, 1.0 lately".
    public var why: String?
    public init(id: String, name: String, link: String? = nil, months: [Int], recentPerMonth: Double = 0, beforePerMonth: Double = 0, lately: Int = 0,
                last: String? = nil, first: String? = nil, sources: [String: Int] = [:], why: String? = nil) {
      self.id = id; self.name = name; self.link = link; self.months = months; self.recentPerMonth = recentPerMonth
      self.beforePerMonth = beforePerMonth; self.lately = lately; self.last = last; self.first = first; self.sources = sources; self.why = why
    }
    init(_ j: J) {
      id = j["id"].string
      name = j["name"].str ?? j["id"].string
      link = j["link"].str
      months = j["months"].array.map { $0.int ?? 0 }
      recentPerMonth = j["recentPerMonth"].double ?? 0
      beforePerMonth = j["beforePerMonth"].double ?? 0
      lately = j["lately"].int ?? 0
      last = j["last"].str
      first = j["first"].str
      sources = j["sources"].object.compactMapValues(\.int)
      why = j["why"].str
    }
  }

  /// "2025-12" … "2026-11".
  public var months: [String]
  /// The newest data per source ("telegram": "2026-11-11").
  public var asOf: [String: String]
  public var today: String?
  public var fading: [Item]
  public var rising: [Item]
  public var lately: [Item]
  public var top: [Item]
  public var counts: [String: Int]
  public var cachedAt: String?
  public var stale: Bool

  public init(months: [String], asOf: [String: String], today: String?, fading: [Item], rising: [Item], lately: [Item], top: [Item] = [],
              counts: [String: Int] = [:], cachedAt: String? = nil, stale: Bool = false) {
    self.months = months; self.asOf = asOf; self.today = today; self.fading = fading; self.rising = rising; self.lately = lately
    self.top = top; self.counts = counts; self.cachedAt = cachedAt; self.stale = stale
  }

  public static func parse(_ data: Data) throws -> PulseAnswer { PulseAnswer(try J.parse(data)) }

  init(_ j: J) {
    months = j["months"].array.compactMap(\.str)
    asOf = j["asOf"].object.compactMapValues(\.str)
    today = j["today"].str
    fading = j["fading"].array.map(Item.init)
    rising = j["rising"].array.map(Item.init)
    lately = j["lately"].array.map(Item.init)
    top = j["top"].array.map(Item.init)
    counts = j["counts"].object.compactMapValues(\.int)
    cachedAt = j["cachedAt"].str
    stale = j["stale"].bool ?? false
  }

  /// A source whose data ends before today's and that is behind: its people look quieter than they are (the Telegram
  /// import stalled on 2026-11-11 while the others went on). Behind is its state's word ([sources], the one every
  /// screen reads); only an older server with no sources list falls back to "more than [days] older than today".
  public func lagging(days: Int = 3, sources: MemorySourceList? = nil) -> [(source: String, asOf: String)] {
    if let sources {
      return asOf.compactMap { k, v in
        let s = sources[k] ?? sources[MemorySourceList.healthToSource[k] ?? k]
        return s?.state.needsLook == true ? (k, v) : nil
      }.sorted { $0.source < $1.source }
    }
    guard let today, let t = PulseAnswer.day(today) else { return [] }
    return asOf.compactMap { k, v in
      guard let d = PulseAnswer.day(v), t.timeIntervalSince(d) > Double(days) * 86_400 else { return nil }
      return (k, v)
    }.sorted { $0.source < $1.source }
  }

  /// "2026-11-11" as a date at noon UTC (nil for anything else).
  public static func day(_ s: String) -> Date? {
    let p = s.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    var c = DateComponents(); c.year = p[0]; c.month = p[1]; c.day = p[2]; c.hour = 12
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
    return cal.date(from: c)
  }
}

// MARK: health

// feature: graphs.debug
/// The knowledge graph's own state: each source's freshness, the counts, and what is off.
public struct GraphHealth: Hashable, Sendable {
  public struct Source: Hashable, Sendable, Identifiable {
    /// telegram | groups | email | meetings | assistant | location | notes | other
    public var id: String
    public var label: String
    public var namespaces: Int
    public var episodes: Int
    /// ISO time of the newest data.
    public var newest: String?
    /// ISO time of the last import's write.
    public var lastWrite: String?
    public var ageDays: Double?
    public var dataAgeDays: Double?
    public var expectEveryDays: Double?
    public var written24h: Int
    public var written7d: Int
    /// ok | stale | manual | off
    public var status: String
    public init(id: String, label: String, namespaces: Int = 0, episodes: Int = 0, newest: String? = nil, lastWrite: String? = nil, ageDays: Double? = nil,
                dataAgeDays: Double? = nil, expectEveryDays: Double? = nil, written24h: Int = 0, written7d: Int = 0, status: String = "ok") {
      self.id = id; self.label = label; self.namespaces = namespaces; self.episodes = episodes; self.newest = newest; self.lastWrite = lastWrite
      self.ageDays = ageDays; self.dataAgeDays = dataAgeDays; self.expectEveryDays = expectEveryDays; self.written24h = written24h
      self.written7d = written7d; self.status = status
    }
    init(_ j: J) {
      id = j["id"].string
      label = j["label"].str ?? j["id"].string
      namespaces = j["namespaces"].int ?? 0
      episodes = j["episodes"].int ?? 0
      newest = j["newest"].str
      lastWrite = j["lastWrite"].str
      ageDays = j["ageDays"].double
      dataAgeDays = j["dataAgeDays"].double
      expectEveryDays = j["expectEveryDays"].double
      written24h = j["written24h"].int ?? 0
      written7d = j["written7d"].int ?? 0
      status = j["status"].str ?? "ok"
      oldest = j["oldest"].str.flatMap { $0.isEmpty ? nil : $0 }
      inGraph = j["inGraph"].bool ?? true
      catalog = j["catalog"].str
    }
    /// The oldest data in the graph (with `newest`: how far back it goes).
    public var oldest: String? = nil
    /// Its data is in the graph (WhatsApp before its first import: not yet).
    public var inGraph = true
    /// The catalog's source it belongs to (Telegram's groups: telegram), when the server says (feature: memory.sources).
    public var catalog: String? = nil
    public var isStale: Bool { status == "stale" }
    /// Its module is off (jagajaga/suslik #29): nothing is expected from it, so it is never behind.
    public var isOff: Bool { status == "off" }
  }

  /// Every source the bot has, in the graph or not (spec §5 Health `catalog`).
  public struct CatalogEntry: Hashable, Sendable, Identifiable {
    /// telegram | whatsapp | gmail | meetings | calendar | contacts | location | notes | garmin | slack | …
    public var id: String
    public var label: String
    public var inGraph: Bool
    public var graphSources: [String]
    public var episodes: Int
    public var newest: String?
    public var oldest: String?
    /// ok | stale | manual | outside
    public var status: String
    /// One plain sentence for the card.
    public var note: String?
    public var how: String?
    public var exportWhere: String?
    public var exportLastWrite: String?
    public init(id: String, label: String, inGraph: Bool, graphSources: [String] = [], episodes: Int = 0, newest: String? = nil, oldest: String? = nil,
                status: String = "ok", note: String? = nil, how: String? = nil, exportWhere: String? = nil, exportLastWrite: String? = nil) {
      self.id = id; self.label = label; self.inGraph = inGraph; self.graphSources = graphSources; self.episodes = episodes; self.newest = newest
      self.oldest = oldest; self.status = status; self.note = note; self.how = how; self.exportWhere = exportWhere; self.exportLastWrite = exportLastWrite
    }
    init(_ j: J) {
      func day(_ k: String) -> String? { j[k].str.flatMap { $0.isEmpty ? nil : $0 } }
      self.init(id: j["id"].string, label: j["label"].str ?? j["id"].string, inGraph: j["inGraph"].bool ?? false,
                graphSources: j["graphSources"].array.compactMap(\.str), episodes: j["episodes"].int ?? 0, newest: day("newest"), oldest: day("oldest"),
                status: j["status"].str ?? "ok", note: j["note"].str, how: j["how"].str, exportWhere: j["export"]["where"].str,
                exportLastWrite: j["export"]["lastWrite"].str)
    }
  }
  public struct Warning: Hashable, Sendable {
    /// warn | info
    public var level: String
    public var source: String?
    public var text: String
    public init(level: String, source: String?, text: String) { self.level = level; self.source = source; self.text = text }
  }

  public var generatedAt: String?
  /// namespaces, episodes, entities, linkedEntities, facts, entitiesWithoutFacts.
  public var totals: [String: Int]
  public var sources: [Source]
  /// future, before1990, invalidBeforeValid, undated.
  public var dates: [String: Int]
  /// active, merged, pendingQuestions (nil: the registry did not answer).
  public var registry: [String: Int]?
  /// people, ties, circles.
  public var network: [String: Int]?
  /// What memory keeps as history: ended (facts whose end came), pastPlans (plans whose day passed); nil: an older server.
  public var history: [String: Int]? = nil
  public var warnings: [Warning]
  public var cachedAt: String?
  public var stale: Bool
  /// Every source the bot has, in the graph or not (empty from an older server).
  public var catalog: [CatalogEntry]

  public init(totals: [String: Int], sources: [Source], dates: [String: Int] = [:], registry: [String: Int]? = nil, network: [String: Int]? = nil,
              warnings: [Warning] = [], generatedAt: String? = nil, cachedAt: String? = nil, stale: Bool = false, catalog: [CatalogEntry] = []) {
    self.totals = totals; self.sources = sources; self.dates = dates; self.registry = registry; self.network = network
    self.warnings = warnings; self.generatedAt = generatedAt; self.cachedAt = cachedAt; self.stale = stale; self.catalog = catalog
  }

  /// The warnings to show as banners: only what no card says. A source with its card ("Telegram · Behind · Nov 18 · 8
  /// days ago") already says its own warning ("Telegram chats: newest data 2026-11-18 (8 days old)…": the same thing
  /// twice on the Memory page, 2026-11-26), and with the catalog drawn its summary line ("Not in the graph: …") says
  /// nothing new either. A warning about something without a card (no source, or one the answer does not list) stays.
  public var shownWarnings: [Warning] {
    let carded = Set(sources.map(\.id))
    return warnings.filter { w in
      guard w.level == "warn" else { return false }
      if let s = w.source, carded.contains(s) { return false }
      return !(!catalog.isEmpty && w.source == "catalog")
    }
  }

  public static func parse(_ data: Data) throws -> GraphHealth { GraphHealth(try J.parse(data)) }

  init(_ j: J) {
    generatedAt = j["generatedAt"].str
    totals = j["totals"].object.compactMapValues(\.int)
    sources = j["sources"].array.map(Source.init)
    dates = j["dates"].object.compactMapValues(\.int)
    registry = j["registry"].exists ? j["registry"].object.compactMapValues(\.int) : nil
    network = j["network"].exists ? j["network"].object.compactMapValues(\.int) : nil
    history = j["history"].exists ? j["history"].object.compactMapValues(\.int) : nil
    warnings = j["warnings"].array.compactMap { w in w["text"].str.map { Warning(level: w["level"].str ?? "info", source: w["source"].str, text: $0) } }
    cachedAt = j["cachedAt"].str
    stale = j["stale"].bool ?? false
    catalog = j["catalog"].array.map(CatalogEntry.init)
  }
}

/// One thing wrong in his data, with what can be done about it.
public struct GraphIssue: Hashable, Sendable, Identifiable {
  public enum Subject: Hashable, Sendable {
    case person(GraphRef)
    case pair(GraphRef, GraphRef)
    case group(ns: String, name: String?, suggestedName: String?)
    case namespace(ns: String, episodes: Int, examples: [String])
    case fact(uuid: String, fact: String, validAt: String?, invalidAt: String?, place: GraphPlace?)
    case source(id: String, label: String, lastWrite: String?, newest: String?)
    case other
  }

  public struct Action: Hashable, Sendable, Identifiable {
    /// open | rename | merge | different | ask | hide | name (and whatever comes later: shown disabled).
    public var kind: String
    public var label: String
    public var available: Bool
    public var link: String?
    public var method: String?
    /// Under the gateway's base ("/api/v1/meetings/v1/people/<id>/rename").
    public var path: String?
    public var body: [String: String]
    /// The body field the owner types ("name" for a rename).
    public var input: String?
    /// For "ask": the chat's first message, for him to send.
    public var prompt: String?
    /// Why it cannot be done yet.
    public var why: String?
    public var id: String { [kind, link, path, body["other"]].compactMap { $0 }.joined(separator: ":") }

    public init(kind: String, label: String, available: Bool = true, link: String? = nil, method: String? = nil, path: String? = nil,
                body: [String: String] = [:], input: String? = nil, prompt: String? = nil, why: String? = nil) {
      self.kind = kind; self.label = label; self.available = available; self.link = link; self.method = method; self.path = path
      self.body = body; self.input = input; self.prompt = prompt; self.why = why
    }

    init(_ j: J) {
      kind = j["kind"].string
      label = j["label"].str ?? j["kind"].string
      link = j["link"].str
      method = j["method"].str
      path = j["path"].str
      body = j["body"].object.compactMapValues(\.str)
      input = j["input"].str
      prompt = j["prompt"].str
      why = j["why"].str
      available = (j["available"].bool ?? true) && Action.doable(kind: kind, link: link, path: path, prompt: prompt)
    }

    /// The routes an action may post to: the people registry's rename / same / different / not-person, behind the
    /// gateway's meetings proxy. Anything else the server might name is refused here, not sent.
    public static func allowed(_ path: String) -> Bool {
      path.range(of: #"^/?api/v1/meetings/v1/people/p_[A-Za-z0-9_-]+/(rename|same|different|not-person)$"#, options: .regularExpression) != nil
        || factPath(path)
    }

    /// A fact's own route from the review of dates: POST /api/v1/graphs/facts/<uuid>/date|remove|fine (feature: memory.page).
    public static func factPath(_ path: String) -> Bool {
      path.range(of: #"^/?api/v1/graphs/facts/[0-9A-Za-z][0-9A-Za-z_-]{7,63}/(date|remove|fine)$"#, options: .regularExpression) != nil
    }

    /// Whether this app can carry it out: a kind it knows with what that kind needs.
    static func doable(kind: String, link: String?, path: String?, prompt: String?) -> Bool {
      switch kind {
      case "open": link != nil
      case "rename", "merge", "different", "not_person": path.map(allowed) ?? false
      case "fix_date", "remove", "fine": path.map(factPath) ?? false
      case "ask": prompt != nil
      default: false
      }
    }
  }

  public var id: String
  /// stale_source | junk_person | duplicate | unnamed_group | stray_namespace | bad_date
  public var kind: String
  /// high | medium | low
  public var severity: String
  public var title: String
  public var detail: String
  public var score: Double
  public var subject: Subject
  public var actions: [Action]

  public init(id: String, kind: String, severity: String, title: String, detail: String = "", score: Double = 0, subject: Subject = .other, actions: [Action] = []) {
    self.id = id; self.kind = kind; self.severity = severity; self.title = title; self.detail = detail; self.score = score
    self.subject = subject; self.actions = actions
  }

  init(_ j: J) {
    id = j["id"].string
    kind = j["kind"].string
    severity = j["severity"].str ?? "low"
    title = j["title"].string
    detail = j["detail"].string
    score = j["score"].double ?? 0
    actions = j["actions"].array.map(Action.init)
    let s = j["subject"]
    switch s["type"].string {
    case "person": subject = .person(GraphRef(s))
    case "pair": subject = .pair(GraphRef(s["a"]), GraphRef(s["b"]))
    case "group": subject = .group(ns: s["ns"].string, name: s["name"].str, suggestedName: s["suggestedName"].str)
    case "namespace": subject = .namespace(ns: s["ns"].string, episodes: s["episodes"].int ?? 0, examples: s["examples"].array.compactMap(\.str))
    case "fact": subject = .fact(uuid: s["uuid"].string, fact: s["fact"].string, validAt: s["validAt"].str, invalidAt: s["invalidAt"].str,
                                 place: s["place"].exists ? GraphPlace(s["place"]) : nil)
    case "source": subject = .source(id: s["id"].string, label: s["label"].str ?? s["id"].string, lastWrite: s["lastWrite"].str, newest: s["newest"].str)
    default: subject = .other
    }
  }

  public var severityRank: Int { severity == "high" ? 0 : severity == "medium" ? 1 : 2 }
}

public struct GraphIssues: Hashable, Sendable {
  public var kinds: [String]
  public var counts: [String: Int]
  public var items: [GraphIssue]
  public var total: Int?
  public var cachedAt: String?
  public var stale: Bool

  public init(kinds: [String] = GraphIssues.allKinds, counts: [String: Int] = [:], items: [GraphIssue], total: Int? = nil, cachedAt: String? = nil, stale: Bool = false) {
    self.kinds = kinds; self.counts = counts; self.items = items; self.total = total; self.cachedAt = cachedAt; self.stale = stale
  }

  public static let allKinds = ["stale_source", "junk_person", "duplicate", "unnamed_group", "stray_namespace", "bad_date"]

  public static func parse(_ data: Data) throws -> GraphIssues { GraphIssues(try J.parse(data)) }

  init(_ j: J) {
    let k = j["kinds"].array.compactMap(\.str)
    kinds = k.isEmpty ? GraphIssues.allKinds : k
    counts = j["counts"].object.compactMapValues(\.int)
    items = j["items"].array.map(GraphIssue.init).filter { !$0.id.isEmpty }
    total = j["truncated"]["total"].int
    cachedAt = j["cachedAt"].str
    stale = j["stale"].bool ?? false
  }

  /// The items of each kind, in the server's order of kinds (the most urgent kinds first), empty kinds left out.
  public var byKind: [(kind: String, items: [GraphIssue])] {
    let order = kinds + Set(items.map(\.kind)).subtracting(kinds).sorted()
    return order.compactMap { k in
      let list = items.filter { $0.kind == k }
      return list.isEmpty ? nil : (k, list)
    }
  }

  /// The count shown for the whole list (the server's, less what was fixed here since).
  public var count: Int { items.count }

  /// An issue fixed here: gone at once (the server's cache keeps it for up to five minutes).
  public mutating func drop(_ id: String) {
    guard let i = items.firstIndex(where: { $0.id == id }) else { return }
    let k = items[i].kind
    items.remove(at: i)
    if let c = counts[k] { counts[k] = max(0, c - 1) }
    if let t = total { total = max(0, t - 1) }
  }
}

/// GET /api/v1/graphs: whether the section is there at all.
public struct GraphsInfo: Hashable, Sendable {
  public var enabled: Bool
  public var views: [String]
  public init(enabled: Bool, views: [String]) { self.enabled = enabled; self.views = views }
}

// MARK: what went wrong

/// A failed graph call, as the section shows it (spec §4 "Empty and error states").
public enum GraphProblem: Hashable, Sendable {
  /// 501, or `enabled: false`.
  case notSetUp
  /// 403: another account.
  case notOwner
  /// 503: graph-tools restarting, Memgraph recovering.
  case restarting
  /// 502: the query failed (the server's sentence).
  case failed(String)
  /// 404: not in his people.
  case unknownPerson(String)
  /// 409: several people go by that name.
  case ambiguous(String, [Candidate])
  /// No answer at all.
  case offline(String)
  case other(String)

  public struct Candidate: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var hint: String?
    public init(id: String, name: String, hint: String? = nil) { self.id = id; self.name = name; self.hint = hint }
  }

  public init(_ e: Error) {
    guard let g = e as? GatewayError else { self = .other(PlainReason.of(e)); return }
    switch g.status {
    case 0: self = .offline(g.message)
    case 501: self = .notSetUp
    case 403: self = .notOwner
    case 503: self = .restarting
    case 502: self = .failed(g.message)
    case 404: self = .unknownPerson(g.message)
    case 409:
      let list = g.body.flatMap { try? J.parse($0) }?["candidates"].array.compactMap { c in
        c["id"].str.map { Candidate(id: $0, name: c["name"].str ?? $0, hint: c["hint"].str) }
      } ?? []
      self = .ambiguous(g.message, list)
    default: self = .other(g.message)
    }
  }

  /// Worth a Try Again button.
  /// A request that was stopped (URLSession's "cancelled", a cancelled task), not one that failed.
  public static func isCancellation(_ e: Error) -> Bool {
    if e is CancellationError { return true }
    if let u = e as? URLError { return u.code == .cancelled }
    if let g = e as? GatewayError, g.status == 0 {
      // The gateway client keeps only URLSession's sentence (in the system's language).
      return ["cancelled", "canceled", URLError(.cancelled).localizedDescription.lowercased()].contains(g.message.lowercased())
    }
    return false
  }

  public var retryable: Bool {
    switch self {
    case .restarting, .failed, .offline, .other: true
    default: false
    }
  }
}

// MARK: calls

/// What to draw.
public enum GraphQuery: Hashable, Sendable {
  /// Circles ask for everyone the server ranks (`networkLimit`): the app reveals them as he zooms in.
  case network(limit: Int = 60)
  /// `id`: a registry id (p_…) or a name.
  case person(String, limit: Int = 40)
  /// `from` nil: him.
  case path(to: String, from: String? = nil, limit: Int = 30)
  case meetings(days: Int = 60, limit: Int = 60)

  var path: String {
    switch self {
    case .network: "api/v1/graphs/network"
    case .person(let id, _): "api/v1/graphs/person/" + GraphQuery.seg(id)
    case .path: "api/v1/graphs/path"
    case .meetings: "api/v1/graphs/meetings"
    }
  }

  var query: [URLQueryItem] {
    switch self {
    case .network(let limit): [URLQueryItem(name: "limit", value: String(limit))]
    case .person(_, let limit): [URLQueryItem(name: "limit", value: String(limit))]
    case .path(let to, let from, let limit):
      [URLQueryItem(name: "to", value: to)] + (from.map { [URLQueryItem(name: "from", value: $0)] } ?? []) + [URLQueryItem(name: "limit", value: String(limit))]
    case .meetings(let days, let limit): [URLQueryItem(name: "days", value: String(days)), URLQueryItem(name: "limit", value: String(limit))]
    }
  }

  /// The most people the circles answer holds (the gateway clamps `limit` to 10...250).
  public static let networkLimit = 250

  static func seg(_ s: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }
}

public extension SectionsBackend {
  func graphsInfo() async throws -> GraphsInfo {
    let j = try J.parse(try await sectionsData("GET", "api/v1/graphs", query: [], body: nil))
    return GraphsInfo(enabled: j["enabled"].bool ?? false, views: j["views"].array.compactMap(\.str))
  }

  func graph(_ q: GraphQuery) async throws -> GraphAnswer {
    try GraphAnswer.parse(try await sectionsData("GET", q.path, query: q.query, body: nil))
  }

  // feature: graphs.circles.names
  /// His own name for a circle (PUT /api/v1/graphs/circles/<key>/name); nil or blank gives it back its generated name.
  /// The name is at most 40 characters, white space folded (as the gateway keeps it).
  func renameCircle(key: String, name: String?) async throws -> GraphCircleName {
    guard !key.isEmpty else { throw GatewayError(status: 400, message: String(localized: "This circle can't be renamed.")) }
    let clean = GraphCircleName.clean(name)
    if let clean, clean.count > GraphCircleName.maxLength {
      throw GatewayError(status: 400, message: String(localized: "A circle's name is at most \(GraphCircleName.maxLength) characters."))
    }
    let body = try JSONSerialization.data(withJSONObject: ["name": clean.map { $0 as Any } ?? NSNull()])
    let data = try await sectionsData("PUT", "api/v1/graphs/circles/\(GraphQuery.seg(key))/name", query: [], body: body)
    return GraphCircleName(try J.parse(data), key: key)
  }

  func graphPulse(months: Int = 12, limit: Int = 15) async throws -> PulseAnswer {
    try PulseAnswer.parse(try await sectionsData("GET", "api/v1/graphs/pulse", query: [URLQueryItem(name: "limit", value: String(limit)),
                                                                                      URLQueryItem(name: "months", value: String(months))], body: nil))
  }

  // feature: graphs.debug
  func graphHealth() async throws -> GraphHealth {
    try GraphHealth.parse(try await sectionsData("GET", "api/v1/graphs/health", query: [], body: nil))
  }

  func graphIssues(kind: String = "all", limit: Int = 200) async throws -> GraphIssues {
    try GraphIssues.parse(try await sectionsData("GET", "api/v1/graphs/issues", query: [URLQueryItem(name: "kind", value: kind),
                                                                                        URLQueryItem(name: "limit", value: String(limit))], body: nil))
  }

  /// An issue's fix: rename (with the name he typed), same person, different people, not a person. Only the people
  /// routes are posted to (`Action.allowed`).
  func graphFix(_ a: GraphIssue.Action, input: String? = nil) async throws {
    try await graphFix(try PendingGraphFix(a, issue: "", input: input))
  }

  /// A fix taken earlier (perhaps offline, GraphFixQueue), sent now.
  func graphFix(_ f: PendingGraphFix) async throws {
    guard GraphIssue.Action.allowed(f.path) else {
      throw GatewayError(status: 400, message: String(localized: "This can't be done from here."))
    }
    let p = f.path.hasPrefix("/") ? String(f.path.dropFirst()) : f.path
    _ = try await sectionsData("POST", p, query: [], body: JSONBody.data(f.body as [String: Any]))
  }
}

// feature: graphs.debug
/// A fix of a data problem as it will be posted: its route and body, the name he typed already in it.
public struct PendingGraphFix: Codable, Equatable, Sendable {
  public var issueId: String
  public var kind: String
  public var path: String
  public var body: [String: String]

  /// The fix an action makes ([input]: the name typed for a rename). Throws (400) what cannot be posted.
  public init(_ a: GraphIssue.Action, issue: String, input: String? = nil) throws {
    guard a.available, let path = a.path, GraphIssue.Action.allowed(path), (a.method ?? "POST").uppercased() == "POST" else {
      throw GatewayError(status: 400, message: String(localized: "This can't be done from here."))
    }
    var body = a.body
    if let key = a.input {
      let v = (input ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      guard !v.isEmpty else { throw GatewayError(status: 400, message: String(localized: "Type a name first.")) }
      body[key] = v
    }
    self.issueId = issue; self.kind = a.kind; self.path = path; self.body = body
  }
}

/// Fixes taken here the server has not confirmed: the problem leaves the list at once, the fix waits here (kept in
/// the defaults, so it survives a restart) while there is no network or no server, and is sent again later. A refused
/// fix (4xx) leaves the queue and its problem comes back. Owner rule: the apps work offline.
public final class GraphFixQueue: @unchecked Sendable {
  private let defaults: UserDefaults?
  private let key: String
  private let lock = NSLock()
  private var fixes: [PendingGraphFix]

  public init(defaults: UserDefaults?, key: String = "graphs.pendingFixes") {
    self.defaults = defaults; self.key = key
    fixes = defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode([PendingGraphFix].self, from: $0) } ?? []
  }

  public var all: [PendingGraphFix] { lock.withLock { fixes } }
  public var ids: Set<String> { Set(all.map(\.issueId)) }

  /// Queue a fix; a newer one for the same problem replaces it.
  public func add(_ f: PendingGraphFix) {
    lock.withLock { fixes.removeAll { $0.issueId == f.issueId }; fixes.append(f) }
    save()
  }

  public func remove(_ issueId: String) {
    lock.withLock { fixes.removeAll { $0.issueId == issueId } }
    save()
  }

  /// Whether a failed attempt waits to be sent again: no answer (offline, DNS, timeout), or the server unreachable or busy.
  public static func retryable(_ e: Error) -> Bool {
    if let g = e as? GatewayError { return g.isNetwork || g.status == 408 || g.status == 429 || g.status >= 500 }
    return e is URLError
  }

  private func save() {
    guard let defaults else { return }
    defaults.set(try? JSONEncoder().encode(all), forKey: key)
  }
}
