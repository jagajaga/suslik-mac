import Foundation

/// The demo's Memory ▸ Contours: the gateway's `/api/v1/contours` and `/api/v1/statements` routes in memory, with an
/// invented owner's invented contours, items, sources and statements, and the server's words as an English server
/// writes them. The first run goes as the host does it: "Suggest my contours" proposes after a few looks, saving the list
/// asks for the floors of the sources others write, confirming them starts the sorting, and the sorting is done a few
/// looks later. The app's demo opens with everything sorted; the captures step through the states (`show`).
public struct DemoContours: Sendable {
  struct C: Sendable {
    var id: String
    var name: String
    var description: String
    var version = 1
    var neverOut = false
    var quotableOk = false
    var items = 0
    var shares = (floor: 0.2, model: 0.7, owner: 0.1)
  }

  struct Label: Sendable { var id: String; var conf: Double; var by: String }

  struct Item: Sendable {
    var ref: String
    var text: String
    var source: String
    var ago: TimeInterval
    var labels: [Label]
    var why: String
    var namesOther = false
    var statesDetail = false
    var inQueue = true
    var quoted = false
    var version = 1
    var sha: String { "\(ref.hashValue & 0xffffff)-\(version)" }
    var isFact: Bool { ref.hasPrefix("edge:") }
  }

  struct Source: Sendable {
    var id: String
    var label: String
    var items: Int
    var others: Bool
    var floor: [String]
    var suggested: [String]
    var reason: String?
    var confirmed: Bool
  }

  struct Statement: Sendable { var id: String; var text: String; var contours: [String]; var updated: TimeInterval }

  var state = ContoursPage.State.ready
  var contours: [C] = Self.starter
  var items: [Item] = Self.demoItems
  var sources: [Source] = Self.demoSources(confirmed: true)
  var statements: [Statement] = Self.demoStatements(Date().timeIntervalSince1970)
  /// Looks left before a proposal is ready, and before the sorting is done.
  var proposingLooks = 0
  var sortingDone = 12_000
  var counter = 0
  var proposalMade: TimeInterval?
  /// The language his contours' names are in (name(in:)), kept when the captures start the page over.
  var lang = "en"

  public init() {}

  // MARK: the cast (all invented)

  static let starter: [C] = [
    C(id: "ct_hq4m7xke", name: "Health", description: "Doctors, treatments, symptoms and anything about my body", neverOut: true, items: 1_234,
      shares: (0.1, 0.8, 0.1)),
    C(id: "ct_mn2r5wpa", name: "Money", description: "Income, savings, bills, debts and what things cost me", neverOut: true, items: 2_310,
      shares: (0.15, 0.8, 0.05)),
    C(id: "ct_wk6t3jcz", name: "Work", description: "Projects, colleagues, plans and meetings at work", items: 4_120, shares: (0.45, 0.5, 0.05)),
    C(id: "ct_hm7f2qla", name: "Home and logistics", description: "Where I live, errands, deliveries and getting around", items: 1_980,
      shares: (0.2, 0.75, 0.05)),
    C(id: "ct_ts5v4nby", name: "Tastes and plans", description: "Food, books, music, trips I want and things I like", quotableOk: true,
      items: 1_506, shares: (0.05, 0.8, 0.15)),
    C(id: "ct_lg3p6dre", name: "Papers and legal", description: "Contracts, documents, the tax office and official letters", neverOut: true,
      items: 412, shares: (0.3, 0.7, 0)),
  ]

  /// The starter contours as an owner who writes in [lang] named them (invented, as the English ones are).
  static let starterNames: [String: [String: (name: String, description: String)]] = [
    "ru": [
      "ct_hq4m7xke": ("Здоровье", "Врачи, лечение, симптомы и всё о моём теле"),
      "ct_mn2r5wpa": ("Деньги", "Доходы, сбережения, счета, долги и сколько что стоит"),
      "ct_wk6t3jcz": ("Работа", "Проекты, коллеги, планы и встречи на работе"),
      "ct_hm7f2qla": ("Дом и быт", "Где я живу, дела, доставки и поездки по городу"),
      "ct_ts5v4nby": ("Вкусы и планы", "Еда, книги, музыка, поездки, которые хочу, и что мне нравится"),
      "ct_lg3p6dre": ("Документы", "Договоры, бумаги, налоговая и официальные письма"),
    ],
  ]

  /// The contours' names and descriptions as an owner writing in [lang] gave them; English stays as it is.
  mutating func name(in lang: String) {
    self.lang = lang
    guard let names = Self.starterNames[lang] else { return }
    for i in contours.indices { if let n = names[contours[i].id] { contours[i].name = n.name; contours[i].description = n.description } }
  }

  static let demoItems: [Item] = [
    Item(ref: "edge:4f1c2a90-1d2e-4c3b-9a01-6b7c8d9e0f11", text: "Alex has a dentist check-up every six months", source: "Notes", ago: 86_400 * 12,
         labels: [Label(id: "ct_hq4m7xke", conf: 0.64, by: "model")], why: "unsure", statesDetail: true),
    Item(ref: "edge:7a2b3c4d-5e6f-4a1b-8c2d-3e4f5a6b7c22", text: "Alex pays the flat's rent on the first day of each month", source: "Gmail",
         ago: 86_400 * 3, labels: [Label(id: "ct_mn2r5wpa", conf: 0.55, by: "model"), Label(id: "ct_hm7f2qla", conf: 0.41, by: "model")],
         why: "unsure", statesDetail: true),
    Item(ref: "episode:9c8b7a6d-5e4f-4d3c-2b1a-0f9e8d7c6b33", text: "Marcus Fairweather: Shall we move the quarterly planning to Thursday? I can bring the draft budget…",
         source: "Telegram groups", ago: 3_600 * 5, labels: [Label(id: "ct_wk6t3jcz", conf: 1, by: "floor"), Label(id: "ct_mn2r5wpa", conf: 0.33, by: "model")],
         why: "unsure", namesOther: true),
    Item(ref: "edge:1b2c3d4e-5f6a-4b7c-8d9e-0f1a2b3c4d44", text: "Alex prefers a window seat on long flights", source: "Telegram", ago: 86_400 * 40,
         labels: [Label(id: "ct_ts5v4nby", conf: 0.91, by: "model")], why: "sample"),
    Item(ref: "edge:2c3d4e5f-6a7b-4c8d-9e0f-1a2b3c4d5e55", text: "Alex is learning Portuguese on weekday evenings", source: "Notes", ago: 86_400 * 9,
         labels: [Label(id: "ct_ts5v4nby", conf: 0.48, by: "model")], why: "unsure", statesDetail: true),
    Item(ref: "edge:3d4e5f6a-7b8c-4d9e-0f1a-2b3c4d5e6f66", text: "Alex's favourite bakery is the one by the river market", source: "Telegram", ago: 86_400 * 2,
         labels: [Label(id: "ct_ts5v4nby", conf: 0.88, by: "model")], why: "sample", inQueue: false),
    Item(ref: "edge:5f6a7b8c-9d0e-4f1a-2b3c-4d5e6f7a8b77", text: "Alex reads a crime novel every month or so", source: "Notes", ago: 86_400 * 21,
         labels: [Label(id: "ct_ts5v4nby", conf: 0.93, by: "model")], why: "sample", inQueue: false, quoted: true),
    Item(ref: "edge:6a7b8c9d-0e1f-4a2b-3c4d-5e6f7a8b9c88", text: "The parcel from the bike shop arrives next Tuesday", source: "Gmail", ago: 86_400,
         labels: [], why: "unsorted"),
    Item(ref: "edge:7b8c9d0e-1f2a-4b3c-4d5e-6f7a8b9c0d99", text: "Alex signed the new flat contract in March", source: "Gmail", ago: 86_400 * 60,
         labels: [Label(id: "ct_lg3p6dre", conf: 0.52, by: "model"), Label(id: "ct_hm7f2qla", conf: 0.5, by: "model")], why: "unsure"),
  ]

  static func demoSources(confirmed: Bool) -> [Source] {
    [
      Source(id: "chats", label: "Telegram chats", items: 3_100, others: true, floor: confirmed ? [] : [], suggested: [],
             reason: "One-to-one chats hold all kinds of things, so each is sorted on its own.", confirmed: true),
      Source(id: "groups", label: "Telegram groups", items: 5_400, others: true, floor: confirmed ? ["ct_wk6t3jcz"] : [], suggested: ["ct_wk6t3jcz"],
             reason: "Your groups are mostly about work: their messages start as Work.", confirmed: confirmed),
      Source(id: "gmail", label: "Gmail", items: 2_200, others: true, floor: confirmed ? ["ct_mn2r5wpa"] : [], suggested: ["ct_mn2r5wpa"],
             reason: "Most of your mail is bills and receipts.", confirmed: confirmed),
      Source(id: "meetings", label: "Meetings", items: 640, others: true, floor: ["ct_wk6t3jcz"], suggested: ["ct_wk6t3jcz"],
             reason: "Your recorded meetings are work meetings.", confirmed: true),
      Source(id: "notes", label: "Notes", items: 660, others: true, floor: [], suggested: [], reason: nil, confirmed: true),
    ]
  }

  // MARK: the words, as an English server writes them

  static let words: [String: String] = [
    "save": "Save", "cancel": "Cancel", "rename": "Rename", "merge": "Merge Into…", "split": "Split in Two", "delete": "Delete…",
    "right": "Right", "moveTo": "Move to…", "also": "Also…", "quote": "May Be Quoted", "unquote": "Not Quotable", "addContour": "Add a Contour",
    "name": "Name", "description": "Description", "needsServer": "This needs a connection to your server. Try again when you are online.",
    "confirm": "Confirm", "add": "Add", "search": "Search this contour's facts",
    "neverOut": "Never leaves", "quotableOk": "Facts may be quoted", "byFloor": "By source", "byModel": "By Suslik", "byOwner": "By you",
    "statement": "Something people may know about you",
  ]

  static func n(_ v: Int) -> String { v.formatted(.number.locale(Locale(identifier: "en_US"))) }
  /// "1 item", "1,234 items": the number grouped as an English server writes it, the noun by it.
  static func count(_ v: Int, _ one: String, _ other: String) -> String { n(v) + " " + (v == 1 ? one : other) }

  // MARK: the routes

  mutating func handle(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, now: Date) throws -> Data {
    let p = path.split(separator: "/").map(String.init)   // api v1 contours|statements [id] [action]
    guard p.count >= 3 else { throw err(404, "Not found") }
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    let t = now.timeIntervalSince1970
    if p[2] == "statements" { return try statementsRoute(method, p, b, t) }
    guard p[2] == "contours" else { throw err(404, "Not found") }
    switch (method, p.count > 3 ? p[3] : nil, p.count > 4 ? p[4] : nil) {
    case ("GET", nil, nil):
      look()
      return json(page(t))
    case ("POST", nil, nil):
      let list = b["contours"] as? [[String: Any]] ?? []
      let names = list.map { ($0["name"] as? String ?? "").trimmingCharacters(in: .whitespaces) }
      if names.contains(where: \.isEmpty) { throw err(400, "Every contour needs a name.") }
      if Set(names.map { $0.lowercased() }).count != names.count { throw err(400, "Two contours have the same name.") }
      let adding = state == .ready || state == .labelling || state == .floors
      if !adding { contours = [] }
      for c in list {
        counter += 1
        contours.append(C(id: "ct_new\(String(format: "%05d", counter))", name: c["name"] as? String ?? "", description: c["description"] as? String ?? "",
                          neverOut: c["never_out"] as? Bool ?? false, quotableOk: c["quotable_ok"] as? Bool ?? false))
      }
      if !adding { sources = Self.demoSources(confirmed: false); state = .floors } else { startSorting() }
      return json(page(t))
    case ("GET", "proposals", nil):
      return json(proposal(t))
    case ("POST", "proposals", nil):
      state = .proposing; proposingLooks = 2; proposalMade = nil
      return json(page(t))
    case ("POST", "preview", nil):
      return json(preview(b))
    case ("POST", "merge", nil):
      guard let from = b["from"] as? String, let into = b["into"] as? String, let a = index(from), let i = index(into) else { throw err(404, "No such contour.") }
      let versions = b["versions"] as? [String: Any] ?? [:]
      if (versions[from] as? Int) != contours[a].version { throw conflict(a) }
      if (versions[into] as? Int) != contours[i].version { throw conflict(i) }
      contours[i].neverOut = contours[i].neverOut || contours[a].neverOut
      contours[i].quotableOk = contours[i].quotableOk && contours[a].quotableOk
      contours[i].items += contours[a].items
      contours[i].version += 1
      for k in items.indices { for l in items[k].labels.indices where items[k].labels[l].id == from { items[k].labels[l].id = into }; items[k].quoted = false }
      contours.remove(at: a)
      startSorting()
      return json(page(t))
    case ("POST", "split", nil):
      guard let id = b["id"] as? String, let i = index(id) else { throw err(404, "No such contour.") }
      if (b["version"] as? Int) != contours[i].version { throw conflict(i) }
      let into = b["into"] as? [[String: Any]] ?? []
      guard into.count == 2 else { throw err(400, "A split makes two contours.") }
      let old = contours.remove(at: i)
      for (k, c) in into.enumerated() {
        counter += 1
        contours.insert(C(id: "ct_spl\(String(format: "%05d", counter))", name: c["name"] as? String ?? "", description: c["description"] as? String ?? "",
                          neverOut: old.neverOut, quotableOk: old.quotableOk), at: i + k)
      }
      startSorting()
      return json(page(t))
    case ("GET", "floors", nil):
      return json(floors())
    case ("PUT", "floors", nil):
      for f in b["floors"] as? [[String: Any]] ?? [] {
        guard let s = f["source"] as? String, let k = sources.firstIndex(where: { $0.id == s }) else { continue }
        sources[k].floor = f["contours"] as? [String] ?? []
        sources[k].confirmed = true
      }
      if state == .floors, sources.allSatisfy(\.confirmed) { startSorting() }
      return json(floors())
    case ("POST", "labels", nil):
      return json(labels(b))
    case ("GET", let id?, "review"):
      return json(itemsAnswer(id, review: true, q: nil, t))
    case ("GET", let id?, "search"):
      return json(itemsAnswer(id, review: false, q: query.first { $0.name == "q" }?.value ?? "", t))
    case ("PATCH", let id?, nil):
      guard let i = index(id) else { throw err(404, "No such contour.") }
      if (b["version"] as? Int) != contours[i].version { throw conflict(i) }
      if let n = b["name"] as? String { contours[i].name = n }
      if let d = b["description"] as? String { contours[i].description = d; contours[i].version += 1; startSorting() }
      if let v = b["never_out"] as? Bool { contours[i].neverOut = v }
      if let v = b["quotable_ok"] as? Bool { contours[i].quotableOk = v; if !v { for k in items.indices where items[k].labels.contains(where: { $0.id == id }) { items[k].quoted = false } } }
      return json(page(t))
    case ("DELETE", let id?, nil):
      guard let i = index(id) else { throw err(404, "No such contour.") }
      if query.first(where: { $0.name == "version" })?.value != String(contours[i].version) { throw conflict(i) }
      contours.remove(at: i)
      for k in items.indices where items[k].labels.contains(where: { $0.id == id }) { items[k].labels = []; items[k].why = "unsorted"; items[k].quoted = false }
      startSorting()
      return json(page(t))
    default:
      throw err(404, "Not found")
    }
  }

  /// A GET of the page: the host's work moves on (a proposal is made, the sorting goes on).
  mutating func look() {
    if state == .proposing {
      proposingLooks -= 1
      if proposingLooks <= 0 { state = .proposal; proposalMade = Date().timeIntervalSince1970 }
    } else if state == .labelling {
      sortingDone = min(12_000, sortingDone + 2_900)
      if sortingDone >= 12_000 { state = .ready }
    }
  }

  mutating func startSorting() {
    state = .labelling
    sortingDone = 3_400
  }

  /// For the captures: the page in [s], as the first run reaches it.
  public mutating func show(_ s: ContoursPage.State) {
    let lang = lang
    self = DemoContours()
    name(in: lang)
    switch s {
    case .start, .proposing, .proposal:
      contours = []; statements = []; sources = Self.demoSources(confirmed: false)
      proposingLooks = 99
      if s == .proposal { proposalMade = Date().timeIntervalSince1970 - 120 }
    case .floors: sources = Self.demoSources(confirmed: false); statements = []
    case .labelling: sortingDone = 3_400
    case .ready: break
    }
    state = s
  }

  static func demoStatements(_ t: TimeInterval) -> [Statement] {
    [Statement(id: "st_q2w3e4r5", text: "I am learning Portuguese and like practising it.", contours: ["ct_ts5v4nby"], updated: t - 86_400 * 4),
     Statement(id: "st_t6y7u8i9", text: "I work from home on Fridays.", contours: ["ct_wk6t3jcz"], updated: t - 86_400 * 11),
     Statement(id: "st_o1p2a3s4", text: "I don't eat meat.", contours: ["ct_ts5v4nby", "ct_hq4m7xke"], updated: t - 3_600 * 3)]
  }

  // MARK: answers

  private func page(_ t: TimeInterval) -> [String: Any] {
    let total = 12_000
    let sorted = state == .ready ? total : state == .labelling ? sortingDone : 0
    let queued = items.filter(\.inQueue)
    let unsortedQueue = queued.filter { $0.labels.isEmpty || $0.labels.contains { $0.conf < 0.7 } }.count
    var o: [String: Any] = [
      "state": state.rawValue, "title": "Contours",
      "text": "Your own labels for how private each part of your memory is. Suslik sorts everything into them; nothing is shared with anyone yet.",
      "banner": NSNull(), "estimate": NSNull(), "action": NSNull(),
      "progress": ["done": sorted, "total": total, "text": "\(Self.n(sorted)) of \(Self.count(total, "item", "items")) sorted"],
      "contours": contours.map { c in contour(c) },
      "unsorted": ["items": total - sorted + 40, "queue": unsortedQueue, "name": "Not sorted yet",
                   "line": "\(Self.count(total - sorted + 40, "item", "items")) · \(unsortedQueue) to check"],
      "links": [] as [[String: Any]],
      "cost": ["usd": state == .start ? 0 : 0.42, "text": "Sorting has cost about $0.42 so far"],
      "words": Self.words, "updated": t - 30,
    ]
    switch state {
    case .start:
      o["estimate"] = ["items": total, "seconds": 5_400, "usd": 1.2, "text": "Sorting all 12,000 items takes about an hour and a half and costs about $1.20."]
      o["action"] = ["id": "propose", "label": "Suggest My Contours"]
      o["cost"] = NSNull()
    case .proposing:
      o["banner"] = ["text": "Suslik is reading a sample of your memory to suggest contours. This takes a minute or two.", "tone": "info"]
    case .proposal:
      o["action"] = ["id": "proposal", "label": "See the Suggested Contours"]
      o["banner"] = ["text": "Suslik suggests six contours. Look them over before anything is sorted.", "tone": "info"]
    case .floors:
      o["action"] = ["id": "floors", "label": "Set Where Things Come From"]
      let open = sources.filter { !$0.confirmed }.map(\.label)
      o["banner"] = ["text": "Nothing from \(open.joined(separator: " or ")) is sorted until you confirm where it comes from.", "tone": "warning"]
    case .labelling, .ready:
      break
    }
    if state != .start && state != .proposing && state != .proposal {
      let toConfirm = sources.filter { !$0.confirmed }.count
      o["links"] = [
        ["id": "statements", "title": "Things People May Know About Me", "line": statementsLine()],
        ["id": "floors", "title": "Where Things Come From", "line": Self.count(sources.count, "source", "sources") + (toConfirm > 0 ? " · \(toConfirm) to confirm" : " · all confirmed")],
        ["id": "quote", "title": "Find Items to Quote", "line": "Mark single facts that may be quoted word for word"],
      ]
    }
    return o
  }

  private func statementsLine() -> String {
    statements.isEmpty ? "None yet" : Self.count(statements.count, "statement", "statements")
  }

  private func contour(_ c: C) -> [String: Any] {
    let queue = items.filter { $0.inQueue && $0.labels.contains { $0.id == c.id } }.count
    var badges: [String] = []
    if c.neverOut { badges.append("Never leaves") }
    if c.quotableOk { badges.append("May be quoted") }
    return [
      "id": c.id, "name": c.name, "description": c.description, "version": c.version, "items": c.items, "queue": queue,
      "shares": ["floor": c.shares.floor, "model": c.shares.model, "owner": c.shares.owner],
      "line": "\(Self.count(c.items, "item", "items")) · \(queue) to check",
      "flags": [
        ["id": "never_out", "label": "Never leaves", "on": c.neverOut, "help": "Nothing in it is ever shared, even once circles exist."],
        ["id": "quotable_ok", "label": "Facts may be quoted", "on": c.quotableOk, "help": "You may mark single facts of it that may be quoted word for word."],
      ],
      "badges": badges,
    ]
  }

  private func proposal(_ t: TimeInterval) -> [String: Any] {
    let ready = state != .start && state != .proposing
    return [
      "state": state == .proposing ? "working" : ready ? "ready" : "none",
      "title": "Suggested Contours",
      "text": "Suslik read 300 items picked at random and suggests these. Rename, delete or add any before you save; nothing is sorted until then.",
      "error": NSNull(),
      "contours": ready ? Self.starter.enumerated().map { i, c in
        ["key": "p\(i + 1)", "name": c.name, "description": c.description,
         "never_out": ["on": c.neverOut, "reason": c.neverOut ? "Things like this are rarely meant for anyone else." : "Some of this may be fine to share later."],
         "quotable_ok": ["on": c.quotableOk, "reason": c.quotableOk ? "Facts like these are usually fine to quote." : "Facts like these could reveal too much when quoted."]]
      } as [[String: Any]] : [],
      "words": Self.words, "made": proposalMade.map { $0 as Any } ?? NSNull(),
    ]
  }

  private func preview(_ b: [String: Any]) -> [String: Any] {
    let op = b["op"] as? String ?? ""
    let c = (b["id"] as? String).flatMap(index).map { contours[$0] }
    let n = c?.items ?? 12_000
    let minutes = max(2, n / 90)
    var narrows: [String] = []
    var confirm = "Confirm"
    switch op {
    case "describe": confirm = "Change and Sort Again"
    case "merge":
      confirm = "Merge"
      if let c, let into = (b["into"] as? String).flatMap(index).map({ contours[$0] }) {
        if c.neverOut && !into.neverOut { narrows.append("\(into.name) becomes “Never leaves”") }
        if c.quotableOk != into.quotableOk { narrows.append("\(into.name) is no longer quotable") }
        narrows.append("Quotable marks in \(c.name) and \(into.name) are dropped")
      }
    case "split": confirm = "Split and Sort Again"
    case "delete":
      confirm = "Delete"
      narrows.append("All of its \(Self.count(n, "item", "items")) stay unsorted until they are sorted again")
    case "add": confirm = "Add and Sort Again"
    default: break
    }
    let usd = Double(n) / 16_000
    return ["items": n, "seconds": minutes * 60, "usd": usd,
            "text": "\(Self.count(n, "item", "items")) will be checked again; answers drawing on them pause until then. About \(Self.count(minutes, "minute", "minutes")), about $\(String(format: "%.2f", usd)).",
            "confirm": confirm, "narrows": narrows]
  }

  private func floors() -> [String: Any] {
    [
      "title": "Where Things Come From",
      "text": "Every item from a source carries its floor as well as its own labels. Nothing from a source other people write is sorted until you confirm its floor.",
      "words": Self.words,
      "sources": sources.map { s in
        ["id": s.id, "label": s.label, "items": s.items, "others": s.others, "floor": s.floor, "suggested": s.suggested,
         "reason": s.reason.map { $0 as Any } ?? NSNull(), "confirmed": s.confirmed,
         "line": Self.count(s.items, "item", "items") + " · " + (s.confirmed ? (s.floor.isEmpty ? "no floor" : "confirmed") : "not confirmed")] as [String: Any]
      },
      "contours": contours.map { ["id": $0.id, "name": $0.name] },
    ]
  }

  private func itemsAnswer(_ id: String, review: Bool, q: String?, _ t: TimeInterval) -> [String: Any] {
    let c = index(id).map { contours[$0] }
    let unsorted = id == "unsorted"
    var list = items.filter { i in
      unsorted ? (i.labels.isEmpty || i.labels.contains { $0.conf < 0.7 && $0.by == "model" }) : i.labels.contains { $0.id == id }
    }
    if review { list = list.filter(\.inQueue) } else {
      let q = (q ?? "").lowercased()
      list = list.filter { $0.isFact && $0.text.lowercased().contains(q) }
    }
    let name = unsorted ? "Not sorted yet" : c?.name ?? ""
    return [
      "contour": ["id": id, "name": name, "quotable_ok": c?.quotableOk ?? false],
      "title": name,
      "text": review ? "Suslik wasn't sure about these, and a few sure ones are here to check how well it sorts. Your answers become your own labels."
        : "Facts of \(name) you may mark as quotable, word for word.",
      "empty": review ? "Nothing to check in \(name)." : "No facts of \(name) match.",
      "items": list.map { item($0, t) }, "more": false, "words": Self.words,
    ]
  }

  private func item(_ i: Item, _ t: TimeInterval) -> [String: Any] {
    var notes: [String] = []
    if i.namesOther { notes.append("Names someone else") }
    if i.statesDetail { notes.append("States an exact time, place or routine") }
    let whyText = switch i.why {
    case "sample": "A random check of a label Suslik is sure of, to measure how well it sorts."
    case "unsorted": "Not sorted yet."
    default: "Suslik wasn't sure where this belongs."
    }
    var quote: Any = NSNull()
    if i.isFact {
      let allQuotable = !i.labels.isEmpty && i.labels.allSatisfy { l in contours.first { $0.id == l.id }?.quotableOk == true }
      let why: Any = i.namesOther ? "It names someone else." as Any : allQuotable ? NSNull() as Any : "One of its contours may not be quoted." as Any
      quote = ["on": i.quoted, "can": !i.namesOther && allQuotable, "why": why]
    }
    return [
      "ref": i.ref, "kind": i.isFact ? "edge" : "episode", "sha256": i.sha, "text": i.text, "source": i.source, "at": t - i.ago,
      "contours": i.labels.map { l in ["id": l.id, "name": contours.first { $0.id == l.id }?.name ?? "", "conf": l.conf, "by": l.by] },
      "why": i.why, "whyText": whyText, "notes": notes, "quote": quote,
    ]
  }

  private mutating func labels(_ b: [String: Any]) -> [String: Any] {
    var done = 0
    var stale: [String] = []
    var refused: [[String: Any]] = []
    for e in b["items"] as? [[String: Any]] ?? [] {
      guard let ref = e["ref"] as? String, let k = items.firstIndex(where: { $0.ref == ref }) else { continue }
      if (e["sha256"] as? String) != items[k].sha { stale.append(ref); continue }
      let to = e["contour"] as? String
      switch e["do"] as? String {
      case "right":
        items[k].labels = items[k].labels.map { Label(id: $0.id, conf: 1, by: "owner") }
        items[k].inQueue = false
      case "move":
        guard let to else { continue }
        let floor = items[k].labels.filter { $0.by == "floor" }
        items[k].labels = floor + [Label(id: to, conf: 1, by: "owner")]
        items[k].inQueue = false
      case "also":
        guard let to else { continue }
        items[k].labels.append(Label(id: to, conf: 1, by: "owner"))
        items[k].inQueue = false
      case "quote", "unquote":
        let on = e["do"] as? String == "quote"
        if on, items[k].namesOther { refused.append(["ref": ref, "why": "It names someone else, so it cannot be quoted."]); continue }
        if on, !items[k].labels.allSatisfy({ l in contours.first { $0.id == l.id }?.quotableOk == true }) {
          refused.append(["ref": ref, "why": "One of its contours may not be quoted."]); continue
        }
        items[k].quoted = on
      default: continue
      }
      done += 1
    }
    return ["done": done, "stale": stale, "refused": refused]
  }

  private mutating func statementsRoute(_ method: String, _ p: [String], _ b: [String: Any], _ t: TimeInterval) throws -> Data {
    func check() throws -> (String, [String]) {
      let text = (b["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
      let ids = b["contours"] as? [String] ?? []
      if text.isEmpty { throw err(400, "Write a sentence about yourself.") }
      if text.count > 280 { throw err(400, "A statement is at most 280 characters.") }
      if ids.isEmpty { throw err(400, "Pick at least one contour.") }
      for name in ["Marcus", "Fairweather", "Anna", "Jan", "Dana"] where text.localizedCaseInsensitiveContains(name) {
        throw GatewayError(status: 400, message: "A statement can only be about you. This one names someone else.",
                           body: Data(#"{"error":"A statement can only be about you. This one names someone else.","code":"names_someone"}"#.utf8))
      }
      return (text, ids)
    }
    switch (method, p.count) {
    case ("GET", 3): break
    case ("POST", 3):
      let (text, ids) = try check()
      counter += 1
      statements.append(Statement(id: "st_new\(String(format: "%05d", counter))", text: text, contours: ids, updated: t))
    case ("PATCH", 4):
      guard let k = statements.firstIndex(where: { $0.id == p[3] }) else { throw err(404, "No such statement.") }
      let (text, ids) = try check()
      statements[k].text = text; statements[k].contours = ids; statements[k].updated = t
    case ("DELETE", 4):
      statements.removeAll { $0.id == p[3] }
    default: throw err(404, "Not found")
    }
    return json([
      "title": "Things People May Know About Me",
      "text": "Short sentences about yourself, in your own words. Nothing is shared with anyone yet; later you choose who may receive each.",
      "empty": "Nothing here yet. Add a sentence about yourself that people may know.",
      "words": Self.words,
      "contours": contours.map { ["id": $0.id, "name": $0.name] },
      "statements": statements.map { s in
        ["id": s.id, "text": s.text, "contours": s.contours, "updated": s.updated,
         "line": contours.filter { s.contours.contains($0.id) }.map(\.name).joined(separator: ", ")] as [String: Any]
      },
    ])
  }

  // MARK: helpers

  private func index(_ id: String) -> Int? { contours.firstIndex { $0.id == id } }

  private func conflict(_ i: Int) -> GatewayError {
    let words = "This contour changed since you opened it. Here it is as it is now."
    let o: [String: Any] = ["error": words, "contour": contour(contours[i])]
    return GatewayError(status: 409, message: words, body: try? JSONSerialization.data(withJSONObject: o))
  }

  private func err(_ status: Int, _ message: String) -> GatewayError {
    GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: ["error": message]))
  }

  private func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }
}

extension DemoBackend {
  func contoursData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) throws -> Data {
    try account.contours.handle(method, path, query: query, body: body, now: Date())
  }

  /// For the captures: Memory ▸ Contours in [state], as the first run reaches it.
  public func showContours(_ state: ContoursPage.State) { account.contours.show(state) }
}
