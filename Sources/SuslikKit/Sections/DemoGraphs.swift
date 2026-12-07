import Foundation

// feature: graphs
/// The demo's Graphs answers, in the gateway's JSON (so the app's parsing is the one the real server meets): a made-up
/// network of six circles around the demo's people, the meetings of the demo's recordings, a pulse, a health report
/// with the Telegram import stalled (as it was on 2026-11-11), and one or more issues of every kind, whose fixes work.
struct DemoGraphs {
  struct Person { var id: String, name: String, circle: Int, weight: Double }
  struct Recording { var id: String, title: String, start: Date, people: [String] }

  let now: Date
  /// Pairs answered "same" or "different" (sorted ids joined by "+"), records merged into another, people renamed here.
  var decided: Set<String> = []
  var merged: Set<String> = []
  var renamed: [String: String] = [:]
  /// Records marked as not a person here (POST …/people/<id>/not-person): out of the issues and the graph.
  var notPeople: Set<String> = []
  /// Facts answered from the review of dates (fixed, removed or kept): gone from the issues.
  var factsDone: Set<String> = []
  /// His own names for circles, by key.
  var circleNames: [String: String] = [:]

  static let you = "p_owner"
  static let circles = ["Circle 1", "Circle 2", "Org A", "University", "Film club", "Lyon", "Tennis club"]
  static let people: [Person] = [
    Person(id: "p_marcus", name: "Marcus Fairweather", circle: 0, weight: 1), Person(id: "p_jan", name: "Jan Novak", circle: 0, weight: 0.82),
    Person(id: "p_lena", name: "Lena Weiss", circle: 0, weight: 0.55), Person(id: "p_marek", name: "Marek Dvořák", circle: 0, weight: 0.42),
    Person(id: "p_sofia", name: "Sofia Ricci", circle: 0, weight: 0.38), Person(id: "p_tomas", name: "Tomás Ortega", circle: 0, weight: 0.3),
    Person(id: "p_ravi", name: "Person A", circle: 1, weight: 0.86), Person(id: "p_bea", name: "Person B", circle: 1, weight: 0.6),
    Person(id: "p_priya", name: "Priya Raman", circle: 1, weight: 0.66), Person(id: "p_ethan", name: "Ethan Cole", circle: 1, weight: 0.4),
    Person(id: "p_maya", name: "Maya Lindgren", circle: 1, weight: 0.35), Person(id: "p_grace", name: "Grace Wu", circle: 1, weight: 0.28),
    Person(id: "p_ivan", name: "Иван Петров", circle: 2, weight: 0.92), Person(id: "p_olga", name: "Ольга Смирнова", circle: 2, weight: 0.7),
    Person(id: "p_kirill", name: "Кирилл Орлов", circle: 2, weight: 0.5), Person(id: "p_nadia", name: "Надя Белова", circle: 2, weight: 0.45),
    Person(id: "p_pavel", name: "Павел Соколов", circle: 2, weight: 0.36), Person(id: "p_misha", name: "Михаил Зайцев", circle: 2, weight: 0.3),
    Person(id: "p_andrey", name: "Андрей Волков", circle: 3, weight: 0.75), Person(id: "p_elena", name: "Елена Кузнецова", circle: 3, weight: 0.52),
    Person(id: "p_sergey", name: "Сергей Фёдоров", circle: 3, weight: 0.44), Person(id: "p_yulia", name: "Юлия Морозова", circle: 3, weight: 0.33),
    Person(id: "p_boris", name: "Борис Лебедев", circle: 3, weight: 0.27),
    Person(id: "p_vera", name: "Вера Павлова", circle: 4, weight: 0.58), Person(id: "p_gleb", name: "Глеб Никитин", circle: 4, weight: 0.41),
    Person(id: "p_daria", name: "Дарья Егорова", circle: 4, weight: 0.34), Person(id: "p_roman", name: "Роман Козлов", circle: 4, weight: 0.25),
    Person(id: "p_anna", name: "Anna Kovacs", circle: 5, weight: 0.8), Person(id: "p_camille", name: "Camille Dubois", circle: 5, weight: 0.5),
    Person(id: "p_louis", name: "Louis Martin", circle: 5, weight: 0.37), Person(id: "p_chloe", name: "Chloé Bernard", circle: 5, weight: 0.3),
    Person(id: "p_hugo", name: "Hugo Laurent", circle: 5, weight: 0.24),
    Person(id: "p_anton", name: "Антон Громов", circle: 6, weight: 0.3), Person(id: "p_tennis", name: "Tennis Club Bot", circle: 6, weight: 0.22),
    Person(id: "p_question", name: "Who is this?", circle: 2, weight: 0.4),
    Person(id: "p_jan2", name: "Jan Nowak", circle: 0, weight: 0.12), Person(id: "p_anna2", name: "Anna Ko.", circle: 5, weight: 0.12),
  ]
  /// Who links which circles (their ties reach into those circles).
  static let bridges: [String: [Int]] = ["p_marcus": [2, 3], "p_anna": [0, 4], "p_ravi": [0], "p_ivan": [3, 0], "p_andrey": [4]]
  /// Records nobody has decided about yet: drawn faintly, and listed as likely duplicates.
  static let duplicates = [("p_jan", "p_jan2", "the same full name"), ("p_anna", "p_anna2", "the registry asks: same person?")]

  init(now: Date) { self.now = now }

  func name(_ id: String) -> String { renamed[id] ?? (id == Self.you ? "Alex" : Self.people.first { $0.id == id }?.name ?? id) }

  // MARK: the ties

  /// Every tie between two people, strongest first: within a circle a stable few, the bridges into their circles.
  var ties: [(a: String, b: String, w: Double, kinds: [String], circle: Int)] {
    var out: [(String, String, Double, [String], Int)] = []
    let people = Self.people.filter { !merged.contains($0.id) && !notPeople.contains($0.id) }
    for (i, p) in people.enumerated() {
      for q in people[(i + 1)...] {
        let h = GraphLayout.unit(p.id + q.id, 7)
        if p.circle == q.circle {
          let strong = (p.weight + q.weight) / 2
          guard h < 0.25 + strong * 0.6 else { continue }
          out.append((p.id, q.id, min(1, 0.25 + strong * 0.8 * (0.6 + 0.4 * h)), h < 0.4 ? ["fact", "group"] : h < 0.7 ? ["group"] : ["mention"], p.circle))
        } else if let b = Self.bridges[p.id], b.contains(q.circle), h < 0.55 {
          out.append((p.id, q.id, 0.3 + 0.4 * h, ["fact"], -1))
        } else if let b = Self.bridges[q.id], b.contains(p.circle), h < 0.55 {
          out.append((p.id, q.id, 0.3 + 0.4 * h, ["fact"], -1))
        }
      }
    }
    return out.sorted { $0.2 > $1.2 }
  }

  static func pair(_ a: String, _ b: String) -> String { [a, b].sorted().joined(separator: "+") }

  func place(circle: Int) -> [String: Any] { ["ns": "tgchat_\(7_100_000 + circle * 37)", "kind": "group", "name": Self.circles[circle]] }
  func chat(_ id: String) -> [String: Any] { ["ns": "tg_\(4_000_000 + Int(GraphLayout.unit(id, 9) * 900_000))", "kind": "chat", "name": name(id), "person": id] }

  func edge(_ t: (a: String, b: String, w: Double, kinds: [String], circle: Int)) -> [String: Any] {
    let facts = Int(3 + t.w * 60)
    var evidence: [[String: Any]] = []
    var detail: [String] = []
    if t.kinds.contains("fact") {
      let p = t.circle >= 0 ? place(circle: t.circle) : chat(t.a)
      evidence.append(["kind": "fact", "count": facts, "place": p])
      detail.append(t.circle >= 0 ? "\(EnglishCount.of(facts, "fact")) in group «\(Self.circles[t.circle])»" : "\(EnglishCount.of(facts, "fact")) in \(name(t.a))'s chat")
    }
    if t.kinds.contains("mention") {
      evidence.append(["kind": "mention", "count": 1, "place": chat(t.b)])
      detail.append("mentioned in \(name(t.b))'s chat")
    }
    if t.kinds.contains("group"), t.circle >= 0 {
      evidence.append(["kind": "group", "count": 1, "place": place(circle: t.circle)])
      detail.append("both in group «\(Self.circles[t.circle])»")
    }
    return ["source": t.a, "target": t.b, "weight": (t.w * 1000).rounded() / 1000, "kinds": t.kinds, "detail": detail.joined(separator: "; "), "evidence": evidence]
  }

  func personNode(_ p: Person, ties: Int, focus: Bool = false, pin: [Double]? = nil, flags: [String] = [], subtitle: String? = nil, group: Int? = nil) -> [String: Any] {
    var o: [String: Any] = ["id": p.id, "kind": "person", "label": String(name(p.id).prefix(24)), "name": name(p.id),
                            "group": group ?? (p.circle < 6 ? p.circle : -1), "weight": p.weight, "subtitle": subtitle ?? Self.circles[p.circle],
                            "detail": "linked to \(ties) of your contacts", "link": "suslik://person/\(p.id)",
                            "meta": ["circle": p.circle, "ties": ties, "betweenness": Self.bridges[p.id] != nil ? 0.12 : 0.01]]
    if focus { o["focus"] = true }
    if let pin { o["pin"] = pin }
    if !flags.isEmpty { o["flags"] = flags }
    return o
  }

  // MARK: views

  // feature: graphs.circles.zoom
  /// A world of his as the circles answer has it since 2026-11-19 late (worlds of people,
  /// ranked, with their ties and names): the model's name, the anchor place's raw title, what it is, its lasting key, the chats
  /// folded into it and why, its newest meeting.
  struct World { var name: String, title: String, kind: String, key: String, merged: [(title: String, reason: String, members: Int)], meeting: String? }
  static let worlds: [World] = [
    World(name: "Circle 1", title: "Group 1 | notes", kind: "group", key: "tgchat_7100000",
          merged: [("Event 1 01.10", "event", 6)], meeting: "Meeting 8"),
    World(name: "Circle 2", title: "Group 2 2026", kind: "group", key: "tgchat_7100037", merged: [("Event 2 01.06", "event", 9)],
          meeting: "Meeting 9"),
    World(name: "Org A", title: "Org A", kind: "org", key: "org:org-a.example", merged: [("Group 2", "workplace", 13), ("33", "unnamed", 7)], meeting: nil),
    World(name: "University course", title: "University course planning", kind: "meetings", key: "meetings:m:course", merged: [], meeting: "University course planning"),
    World(name: "Film club crew (F-5)", title: "Ф-5 | Кинокружок", kind: "group", key: "tgchat_7100148", merged: [("Ф-5 _ Кинокружок", "same", 10)], meeting: nil),
    World(name: "Lyon friends", title: "Lyon 🥐", kind: "group", key: "wachat_3361234-15", merged: [("ДР Леры 05.05 🎉", "event", 8)], meeting: nil),
    World(name: "Tennis club", title: "Tennis Tuesdays", kind: "group", key: "tgchat_7100222", merged: [], meeting: nil),
    World(name: "Riverside High, class of 2030", title: "year2030@riverside.example", kind: "group", key: "tgchat_7100259",
          merged: [("Quiz night 2030 2031", "event", 11), ("year2030@riverside.example", "same", 14)], meeting: nil),
  ]
  /// Made-up members per world on top of the demo's own people, so zooming in has someone to show.
  static let extra = [8, 14, 26, 6, 9, 11, 6, 13]
  static let first = ["Alex", "Мария", "Ben", "Ольга", "Chris", "Никита", "Emma", "Пётр", "Jonas", "Юлия", "Kate", "Роман", "Leo", "Таня", "Mila",
                      "Глеб", "Noah", "Вика", "Omar", "Аня"]
  static let last = ["Stone", "Иванова", "Fischer", "Белов", "Novak", "Егорова", "Reyes", "Зайцев", "Holm", "Кузнецова", "Park", "Соловьёв", "Brandt",
                     "Лаптева", "Costa"]

  /// A world's name as served: his own, else the model's.
  func worldName(_ c: Int) -> String { circleNames[Self.worlds[c].key] ?? Self.worlds[c].name }

  /// Everyone in the circles: (id, name, own world, importance), the demo's people first, then the made-up ones.
  var worldPeople: [(id: String, name: String, circle: Int, importance: Double)] {
    var out: [(String, String, Int, Double)] = []
    for p in Self.people where !merged.contains(p.id) && p.id != "p_question" && p.id != "p_tennis" {
      out.append((p.id, name(p.id), p.circle, p.weight * 0.95))
    }
    var k = 0
    for c in Self.worlds.indices {
      for j in 0..<Self.extra[c] {
        let n = Self.first[(k * 7 + c) % Self.first.count] + " " + Self.last[(k * 5 + j) % Self.last.count]
        out.append(("p_x\(c)_\(j)", n, c, Double(480 - (k * 53) % 430) / 1000))
        k += 1
      }
    }
    return out
  }

  /// His circles: every member of eight worlds, ranked for the app's semantic zoom (each world's two leads first, then
  /// by importance), the strong ties among them (each person's two to people of their world ranked above them; the
  /// bridges into other worlds marked), each world's key, name, title, what it is made of, its meeting; his renames.
  func network(limit: Int) -> [String: Any] {
    let all = worldPeople
    let byImportance = all.indices.sorted { (all[$0].importance, all[$1].id) > (all[$1].importance, all[$0].id) }
    var leads = Set<Int>()
    for c in Self.worlds.indices { for i in byImportance.filter({ all[$0].circle == c }).prefix(2) { leads.insert(i) } }
    let order = byImportance.filter(leads.contains) + byImportance.filter { !leads.contains($0) }
    let n = order.count
    let pos = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
    func rank(_ k: Int) -> Double { n > 1 ? ((1 - Double(k) / Double(n - 1)) * 10_000).rounded() / 10_000 : 1 }
    let shown = Set(order.prefix(limit))
    // A few of the demo's people are in other worlds too.
    func circles(_ i: Int) -> [Int] { [all[i].circle] + (Self.bridges[all[i].id] ?? []).filter { $0 != all[i].circle } }
    var nodes: [[String: Any]] = []
    for (k, i) in order.enumerated() where shown.contains(i) {
      let p = all[i], cs = circles(i)
      var meta: [String: Any] = ["circle": p.circle, "circles": cs, "importance": (p.importance * 1000).rounded() / 1000,
                                 "last": DemoSections.day(now.addingTimeInterval(-Double(1 + (i * 13) % 300) * 86_400)), "ties": 2 + i % 9]
      if leads.contains(i) { meta["lead"] = true }
      var node: [String: Any] = ["id": p.id, "kind": "person", "label": String(p.name.prefix(24)), "name": p.name, "group": p.circle,
                                 "weight": (sqrt(p.importance) * 1000).rounded() / 1000, "rank": rank(k), "link": "suslik://person/\(p.id)",
                                 "subtitle": cs.map(worldName).joined(separator: " · "), "meta": meta,
                                 "detail": cs.count > 1 ? "in \(cs.count) of your circles" : "in «\(worldName(p.circle))»",
                                 "evidence": cs.map { worldEvidence($0) }]
      if cs.count > 1 { node["flags"] = ["bridge"] }
      nodes.append(node)
    }
    // Ties: two to people of their own world ranked above them, and each bridge to the lead of the other world.
    var edges: [[String: Any]] = []
    var seen = Set<String>()
    func tie(_ a: Int, _ b: Int, world c: Int, weight w: Double, bridge: Bool) {
      guard a != b, shown.contains(a), shown.contains(b), seen.insert(Self.pair(all[a].id, all[b].id)).inserted else { return }
      let ev = worldEvidence(c)
      let kind = ev["kind"] as? String == "attended" ? "attended" : "group"
      var e: [String: Any] = ["source": all[a].id, "target": all[b].id, "weight": (w * 1000).rounded() / 1000, "kinds": [kind], "strength": "strong",
                              "evidence": [ev], "rank": rank(max(pos[a]!, pos[b]!)),
                              "detail": kind == "attended" ? "both at 4 meetings" : "both in group «\(Self.worlds[c].title)»"]
      if bridge { e["bridge"] = true }
      edges.append(e)
    }
    for (k, i) in order.enumerated() where k > 0 {
      let above = order.prefix(k).filter { all[$0].circle == all[i].circle }
      guard !above.isEmpty else { continue }
      tie(i, above[(i * 7) % above.count], world: all[i].circle, weight: 0.2 + Double((i * 31 + k * 17) % 70) / 100, bridge: false)
      tie(i, above[(i * 3 + 1) % above.count], world: all[i].circle, weight: 0.2 + Double((i * 13 + k * 7) % 60) / 100, bridge: false)
    }
    for i in order where circles(i).count > 1 {
      for c in circles(i).dropFirst() {
        guard let lead = order.first(where: { all[$0].circle == c }) else { continue }
        tie(i, lead, world: c, weight: 0.35 + Double((i + c) % 40) / 100, bridge: true)
      }
    }
    let groups: [[String: Any]] = Self.worlds.indices.map { c in
      let w = Self.worlds[c]
      let members = byImportance.filter { circles($0).contains(c) }.map { all[$0].id }
      var g: [String: Any] = ["id": c, "circle": c, "key": w.key, "color": c, "kind": w.kind, "label": worldName(c),
                              "placeLabel": w.title.replacingOccurrences(of: " | ", with: " · "), "title": w.title,
                              "nameSource": circleNames[w.key] != nil ? "owner" : "generated", "generatedName": w.name,
                              "size": members.count, "shown": members.filter { id in nodes.contains { $0["id"] as? String == id } }.count,
                              "members": members, "leads": order.filter { all[$0].circle == c && leads.contains($0) }.prefix(2).map { all[$0].id },
                              "top": Array(members.prefix(3)), "last": DemoSections.day(now.addingTimeInterval(-Double(1 + c * 9) * 86_400)),
                              "evidence": [worldEvidence(c)], "places": [["ns": w.key, "kind": w.kind == "meetings" ? "meetings" : "group", "name": w.title]]]
      if w.kind == "group" { g["link"] = "tg://openmessage?chat_id=-\(7_100_000 + c * 37)" }
      if !w.merged.isEmpty { g["merged"] = w.merged.map { ["title": $0.title, "kind": "group", "reason": $0.reason, "members": $0.members] } }
      if let m = w.meeting {
        g["meetings"] = [["id": "m_world\(c)", "title": m, "date": DemoSections.day(now.addingTimeInterval(-Double(3 + c) * 86_400)), "link": "suslik://meeting/rec_kickoff"]]
      }
      return g
    }
    let bridges: [[String: Any]] = order.filter { circles($0).count > 1 && shown.contains($0) }.map { i in
      ["id": all[i].id, "name": all[i].name, "score": Double(circles(i).count), "circles": circles(i)]
    }
    let dropped: [[String: Any]] = [["title": "ЛеТнИй 2030 сЛёТ", "kind": "group", "reason": "event", "members": 13],
                                    ["title": "01/02/2024", "kind": "group", "reason": "unnamed", "members": 2],
                                    ["title": "Шахматы | Кружок Пример", "kind": "group", "reason": "fewer people", "members": 8]]
    return ["view": "network", "layout": "contexts", "title": "Your circles", "nodes": nodes, "edges": edges, "groups": groups, "bridges": bridges,
            "dropped": dropped, "metrics": ["people": n, "circles": Self.worlds.count, "candidates": 40, "dropped": 12, "ties": edges.count * 3],
            "truncated": ["total": n, "shown": nodes.count]]
  }

  /// What makes [c] a circle: its group chat, its meetings, its workplace.
  func worldEvidence(_ c: Int) -> [String: Any] {
    let w = Self.worlds[c]
    switch w.kind {
    case "meetings":
      let d = DemoSections.day(now.addingTimeInterval(-Double(3 + c) * 86_400))
      return ["kind": "attended", "strength": "strong", "count": 4, "id": "rec_kickoff", "title": w.meeting ?? w.title, "date": d,
              "place": ["ns": "meetings", "kind": "meetings", "name": "Recorded meetings"],
              "items": [["id": "rec_kickoff", "title": w.meeting ?? w.title, "date": d, "link": "suslik://meeting/rec_kickoff"]]]
    case "org": return ["kind": "org", "strength": "strong", "count": 1, "id": String(w.key.dropFirst(4)), "title": w.title]
    default:
      return ["kind": "group", "strength": "strong", "count": 1, "id": w.key, "title": w.title, "members": 9 + c * 2,
              "date": DemoSections.day(now.addingTimeInterval(-Double(2 + c) * 86_400)), "first": DemoSections.day(now.addingTimeInterval(-Double(900 + c * 40) * 86_400)),
              "place": ["ns": w.key, "kind": "group", "name": w.title]]
    }
  }

  // feature: graphs.circles.names
  /// PUT …/graphs/circles/<key>/name {name}: his name sticks; null or "" gives back the generated one.
  mutating func renameCircle(_ key: String, name raw: String?) throws -> [String: Any] {
    guard let w = Self.worlds.first(where: { $0.key == key }) else { throw GatewayError(status: 404, message: "No such circle") }
    let name = GraphCircleName.clean(raw)
    if let name, name.count > GraphCircleName.maxLength { throw GatewayError(status: 400, message: "name must be at most 40 characters") }
    circleNames[key] = name
    return ["key": key, "label": name ?? w.name, "nameSource": name == nil ? "generated" : "owner", "generatedName": w.name,
            "placeLabel": w.title.replacingOccurrences(of: " | ", with: " · ")]
  }

  /// Why [person] is in circle [c]: the group chat (or the meetings) they share with him.
  func circleEvidence(_ c: Int, for person: String) -> [String: Any] {
    if c == 3 {
      return ["kind": "attended", "strength": "strong", "count": 2, "title": "University course planning", "date": DemoSections.day(now.addingTimeInterval(-41 * 86_400)),
              "items": [["id": "m_course", "title": "University course planning", "date": DemoSections.day(now.addingTimeInterval(-41 * 86_400))]]]
    }
    return ["kind": "group", "strength": "strong", "count": 1, "id": "tgchat_\(7_100_000 + c * 37)", "title": Self.circles[c], "members": 12,
            "place": place(circle: c), "link": "tg://openmessage?chat_id=-\(7_100_000 + c * 37)",
            "date": DemoSections.day(now.addingTimeInterval(-Double(c * 3 + 1) * 86_400))]
  }

  /// A registry id, or the one person a name matches (404 none, 409 several, with the candidates).
  func resolve(_ who: String) throws -> Person {
    if let p = Self.people.first(where: { $0.id == who }) { return p }
    let q = who.trimmingCharacters(in: .whitespaces)
    let hits = Self.people.filter { name($0.id).localizedCaseInsensitiveContains(q) }
    if hits.count == 1 { return hits[0] }
    if hits.isEmpty { throw GatewayError(status: 404, message: "'\(q)' is not in the people registry") }
    let body: [String: Any] = ["error": "'\(q)' matches several people",
                               "candidates": hits.map { ["id": $0.id, "name": name($0.id), "hint": Self.circles[$0.circle]] }]
    throw GatewayError(status: 409, message: "'\(q)' matches several people", body: try? JSONSerialization.data(withJSONObject: body))
  }

  func person(_ who: String, limit: Int) throws -> [String: Any] {
    let p = try resolve(who)
    let ties = self.ties
    let mine = ties.filter { $0.a == p.id || $0.b == p.id }.prefix(limit - 1)
    guard !mine.isEmpty else {
      var answer = try path(to: p.id, from: nil, limit: 30)
      answer["note"] = "\(name(p.id)) is tied only to you"
      return answer
    }
    let around = Set(mine.map { $0.a == p.id ? $0.b : $0.a })
    // Their contacts' ties among themselves too (faint: "indirect").
    let among = ties.filter { around.contains($0.a) && around.contains($0.b) }
    let byId = Dictionary(uniqueKeysWithValues: Self.people.map { ($0.id, $0) })
    var nodes = [personNode(p, ties: mine.count, focus: true, pin: [0, 0])]
    for id in around.sorted() {
      guard var q = byId[id] else { continue }
      q.weight = mine.first { $0.a == id || $0.b == id }.map(\.w) ?? 0.3
      nodes.append(personNode(q, ties: ties.filter { $0.a == id || $0.b == id }.count))
    }
    let used = Set(nodes.compactMap { ($0["meta"] as? [String: Any])?["circle"] as? Int })
    return ["view": "person", "title": "Network around \(name(p.id))", "nodes": nodes, "edges": (Array(mine) + among).map(edge),
            "subject": ["id": p.id, "name": name(p.id), "link": "suslik://person/\(p.id)"],
            "groups": used.sorted().map { c in ["id": c, "label": Self.circles[c], "size": Self.people.filter { $0.circle == c }.count * 4 + 3, "circle": c, "color": c < 6 ? c : -1] },
            "metrics": ["ties": mine.count, "circle": p.circle], "truncated": ["total": mine.count + 1, "shown": nodes.count]]
  }

  func path(to: String, from: String?, limit: Int) throws -> [String: Any] {
    let them = try resolve(to)
    let src: Person? = try from.map { try resolve($0) }
    let ties = self.ties
    func near(_ id: String) -> [String: Double] {
      var out: [String: Double] = [:]
      for t in ties where t.a == id || t.b == id { out[t.a == id ? t.b : t.a] = t.w }
      return out
    }
    let theirs = near(them.id)
    // Him: everyone with a chat of their own, his weight as theirs.
    let ours = src.map { near($0.id) } ?? Dictionary(uniqueKeysWithValues: Self.people.filter { $0.circle != 6 }.map { ($0.id, $0.weight) })
    let mutual = theirs.keys.filter { ours[$0] != nil && $0 != src?.id }.sorted { min(theirs[$0]!, ours[$0]!) > min(theirs[$1]!, ours[$1]!) }
    let you: [String: Any] = src.map { personNode($0, ties: 0, focus: true, pin: [-0.82, 0], group: 0) }
      ?? ["id": Self.you, "kind": "you", "label": "You", "name": "Alex", "group": 0, "weight": 1, "focus": true, "pin": [-0.82, 0]]
    let fromId = src?.id ?? Self.you
    var nodes: [[String: Any]] = [you, personNode(them, ties: theirs.count, focus: true, pin: [0.82, 0], group: 0)]
    var edges: [[String: Any]] = []
    var places: [[String: Any]] = []
    let direct = src == nil && them.circle != 6
    if direct {
      places.append(chat(them.id))
      places.append(place(circle: them.circle))
      if recordings.contains(where: { $0.people.contains(them.id) }) { places.append(["ns": "meetings", "kind": "meetings", "name": "Recorded meetings"]) }
    } else if let s = src, s.circle == them.circle {
      places.append(place(circle: them.circle))
    }
    for pl in places {
      let ns = pl["ns"] as! String
      let kind = pl["kind"] as! String
      let label = kind == "chat" ? "Chat" : kind == "meetings" ? "Meetings" : (pl["name"] as? String ?? ns)
      var n: [String: Any] = ["id": "ns:\(ns)", "kind": "place", "label": String(label.prefix(24)), "name": pl["name"] ?? ns, "group": 2, "weight": 0.5,
                              "subtitle": kind, "place": pl]
      if let p = pl["person"] { n["link"] = "suslik://person/\(p)" }
      nodes.append(n)
      edges.append(["source": "ns:\(ns)", "target": fromId, "weight": 0.6, "kinds": [kind]])
      edges.append(["source": "ns:\(ns)", "target": them.id, "weight": 0.6, "kinds": [kind]])
    }
    let byId = Dictionary(uniqueKeysWithValues: Self.people.map { ($0.id, $0) })
    var chain: [String]? = nil
    // Only those both talk to are intros; the ones merely named with them go to "also named together".
    let talking = mutual.filter { id in ties.contains { ($0.a == id && $0.b == them.id || $0.b == id && $0.a == them.id) && !$0.kinds.allSatisfy { $0 == "mention" } } }
    let named = mutual.filter { !talking.contains($0) }
    for id in talking.prefix(max(0, limit - nodes.count)) {
      guard let q = byId[id] else { continue }
      nodes.append(personNode(q, ties: 0, flags: ["mutual"], subtitle: "mutual contact", group: 1))
      edges.append(["source": fromId, "target": id, "weight": ours[id]!, "kinds": ["dm"], "strength": "strong",
                    "evidence": [["kind": "dm", "strength": "strong", "count": Int(5 + ours[id]! * 80), "id": chat(id)["ns"]!, "title": name(id),
                                  "place": chat(id), "date": DemoSections.day(now.addingTimeInterval(-3 * 86_400)),
                                  "first": DemoSections.day(now.addingTimeInterval(-400 * 86_400)), "link": "suslik://person/\(id)"]]])
      edges.append(edge(ties.first { ($0.a == id && $0.b == them.id) || ($0.b == id && $0.a == them.id) }!))
    }
    if !direct, mutual.isEmpty, let via = Self.people.first(where: { $0.circle == them.circle && $0.id != them.id && Self.bridges[$0.id] != nil })
        ?? Self.people.first(where: { theirs[$0.id] != nil }) {
      chain = [fromId, via.id, them.id]
      nodes.append(personNode(via, ties: 0, flags: ["chain"], subtitle: "between you", group: 1))
      edges.append(["source": fromId, "target": via.id, "weight": 0.5, "kinds": ["fact"]])
      edges.append(["source": via.id, "target": them.id, "weight": 0.4, "kinds": ["group"]])
    }
    return ["view": "path", "title": "How you know \(name(them.id))", "nodes": nodes, "edges": edges,
            "subject": ["id": them.id, "name": name(them.id), "link": "suslik://person/\(them.id)"],
            "source": ["id": fromId, "name": src.map { name($0.id) } ?? "Alex", "you": src == nil],
            "summary": ["direct": direct, "places": places, "mutual": talking, "mutualTotal": talking.count, "chain": chain as Any? ?? NSNull(),
                        "directEvidence": direct ? directEvidence(them) : [],
                        "alsoMentioned": named.prefix(12).map { id in
                          ["id": id, "name": name(id), "link": "suslik://person/\(id)",
                           "evidence": [["kind": "meeting", "strength": "weak", "count": 1, "title": "Kick-off meeting",
                                         "date": DemoSections.day(now.addingTimeInterval(-5 * 86_400)),
                                         "items": [["id": "rec_kickoff", "title": "Kick-off meeting", "date": DemoSections.day(now.addingTimeInterval(-5 * 86_400)),
                                                    "link": "suslik://meeting/rec_kickoff"]]]]]
                        }, "alsoMentionedTotal": named.count],
            "groups": [["id": 0, "label": "you and them", "color": 0], ["id": 1, "label": src == nil ? "mutual contacts" : "between them", "color": 1],
                       ["id": 2, "label": "where you talk", "color": 2]]]
  }

  /// What ties him to [p] directly: their chat, their group, the meetings both attended.
  func directEvidence(_ p: Person) -> [[String: Any]] {
    var out: [[String: Any]] = [["kind": "dm", "strength": "strong", "count": Int(10 + p.weight * 200), "id": chat(p.id)["ns"]!, "title": name(p.id),
                                 "place": chat(p.id), "date": DemoSections.day(now.addingTimeInterval(-86_400)),
                                 "first": DemoSections.day(now.addingTimeInterval(-700 * 86_400)), "link": "suslik://person/\(p.id)"],
                                circleEvidence(p.circle, for: p.id)]
    let met = recordings.filter { $0.people.contains(p.id) }
    if !met.isEmpty {
      out.append(["kind": "attended", "strength": "strong", "count": met.count, "title": met[0].title, "date": DemoSections.day(met[0].start),
                  "first": DemoSections.day(met.last!.start),
                  "items": met.map { r in ["id": r.id, "title": r.title, "date": DemoSections.day(r.start), "link": "suslik://meeting/\(r.id)"] }])
    }
    return out
  }

  /// The demo's recordings plus a few more, with who was in them and what they were about.
  var recordings: [Recording] {
    func ago(_ days: Int, _ hour: Int) -> Date {
      let cal = Calendar.current
      let d = cal.date(byAdding: .day, value: -days, to: now) ?? now
      return cal.date(bySettingHour: hour, minute: 0, second: 0, of: d) ?? d
    }
    return [
      Recording(id: "rec_coffee", title: "Coffee with Jan", start: ago(1, 9), people: ["p_jan"]),
      Recording(id: "rec_pitch", title: "Meeting 2", start: ago(2, 11), people: ["p_ravi", "p_bea"]),
      Recording(id: "rec_kickoff", title: "Kick-off meeting", start: ago(5, 15), people: ["p_marcus", "p_jan"]),
      Recording(id: "rec_bank", title: "Flat lease and deposit", start: ago(8, 10), people: ["p_anna"]),
      Recording(id: "rec_hiring", title: "Meeting 3", start: ago(12, 14), people: ["p_lena"]),
      Recording(id: "rec_design", title: "Meeting 4", start: ago(20, 16), people: ["p_anna"]),
      Recording(id: "m_priya", title: "Meeting 5", start: ago(26, 18), people: ["p_priya", "p_ravi"]),
      Recording(id: "m_6", title: "Meeting 6", start: ago(33, 19), people: ["p_marcus", "p_marek", "p_sofia"]),
      Recording(id: "m_course", title: "University course planning", start: ago(41, 12), people: ["p_andrey", "p_elena"]),
      Recording(id: "m_7", title: "Meeting 7", start: ago(48, 17), people: ["p_ravi", "p_priya", "p_ethan"]),
      Recording(id: "m_film", title: "Short film pitch", start: ago(75, 20), people: ["p_vera"]),
    ]
  }

  static let topics: [String: [String]] = [
    "rec_coffee": ["Topic 1", "Topic 2"], "rec_pitch": ["Topic 3", "Topic 1", "Topic 4"],
    "rec_kickoff": ["Topic 5", "Topic 1", "Topic 4", "Topic 6"], "rec_bank": ["Lease", "Deposit"],
    "rec_hiring": ["Topic 5", "Hiring"], "rec_design": ["Topic 7"], "m_priya": ["Topic 3", "Topic 1"],
    "m_6": ["Topic 5", "Topic 6"], "m_course": ["Topic 6", "Teaching"], "m_7": ["Topic 3", "Lease"], "m_film": ["Short film"],
  ]

  func meetings(days: Int, limit: Int) -> [String: Any] {
    let since = now.addingTimeInterval(-Double(days) * 86_400)
    let list = recordings.filter { $0.start >= since }.sorted { $0.start > $1.start }
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "d MMM"
    var nodes: [[String: Any]] = []
    var edges: [[String: Any]] = []
    var seen: [String: Int] = [:]
    for r in list {
      for p in r.people { seen["p:" + p, default: 0] += 1 }
      for t in Self.topics[r.id] ?? [] { seen["t:" + t, default: 0] += 1 }
    }
    // People and topics named in two or more of them (one meeting is not a pattern).
    let kept = seen.filter { $0.value >= 2 }
    let top = Double(kept.values.max() ?? 1)
    for r in list {
      let real = r.id.hasPrefix("rec_")
      var n: [String: Any] = ["id": "m:\(r.id)", "kind": "meeting", "label": f.string(from: r.start), "name": r.title, "group": 0,
                              "weight": 0.8, "subtitle": DemoSections.day(r.start),
                              "meta": ["date": DemoSections.day(r.start), "recordingId": real ? r.id as Any : NSNull()]]
      if real { n["link"] = "suslik://meeting/\(r.id)" }
      nodes.append(n)
      for p in r.people where kept["p:" + p] != nil { edges.append(["source": "m:\(r.id)", "target": p, "weight": 1, "kinds": ["mention"]]) }
      for t in Self.topics[r.id] ?? [] where kept["t:" + t] != nil {
        edges.append(["source": "m:\(r.id)", "target": "t:" + t.lowercased(), "weight": 1, "kinds": ["mention"]])
      }
    }
    for (k, c) in kept.sorted(by: { $0.key < $1.key }) {
      let id = String(k.dropFirst(2))
      if k.hasPrefix("p:") {
        nodes.append(["id": id, "kind": "person", "label": name(id), "name": name(id), "group": 1, "weight": 0.4 + 0.6 * Double(c) / top,
                      "subtitle": "in \(EnglishCount.of(c, "meeting"))", "link": "suslik://person/\(id)", "meta": ["meetings": c]])
      } else {
        nodes.append(["id": "t:" + id.lowercased(), "kind": "topic", "label": id, "name": id, "group": 2, "weight": 0.4 + 0.6 * Double(c) / top,
                      "subtitle": "in \(EnglishCount.of(c, "meeting"))", "meta": ["meetings": c]])
      }
    }
    // The storylines: meetings sharing a topic and someone.
    let threadDefs: [(String, String, [String], [String])] = [
      ("t_1", "Thread 1", ["Topic 1", "Topic 5", "Topic 4"], ["rec_coffee", "rec_kickoff", "rec_hiring", "m_6"]),
      ("t_2", "Thread 2", ["Topic 3", "Lease"], ["rec_pitch", "m_priya", "m_7"]),
      ("t_flat", "Flat move", ["Topic 7", "Deposit"], ["rec_bank", "rec_design"]),
    ]
    let inWindow = Set(list.map(\.id))
    var used = Set<String>()
    func meetingJSON(_ r: Recording) -> [String: Any] {
      var m: [String: Any] = ["id": "m:\(r.id)", "title": r.title, "date": DemoSections.day(r.start), "people": r.people, "topics": Self.topics[r.id] ?? []]
      if r.id.hasPrefix("rec_") { m["link"] = "suslik://meeting/\(r.id)"; m["recordingId"] = r.id }
      let tf = DateFormatter(); tf.dateFormat = "HH:mm"; m["time"] = tf.string(from: r.start)
      return m
    }
    let threads: [[String: Any]] = threadDefs.compactMap { id, title, topics, ids in
      let rs = recordings.filter { ids.contains($0.id) && inWindow.contains($0.id) }.sorted { $0.start < $1.start }
      guard rs.count >= 2 else { return nil }
      used.formUnion(rs.map(\.id))
      let people = Dictionary(grouping: rs.flatMap(\.people), by: { $0 }).map { ($0.key, $0.value.count) }.sorted { ($0.1, $1.0) > ($1.1, $0.0) }
      return ["id": id, "title": title, "topics": topics, "people": people.map { ["id": $0.0, "name": name($0.0), "count": $0.1] },
              "meetings": rs.map(meetingJSON)]
    }
    let loose = list.filter { !used.contains($0.id) }.sorted { $0.start < $1.start }.map(meetingJSON)
    return ["view": "meetings", "title": "Meetings of the last \(EnglishCount.of(days, "day"))", "nodes": Array(nodes.prefix(limit)), "edges": edges,
            "threads": threads, "loose": loose,
            "groups": [["id": 0, "label": "meetings", "color": 0], ["id": 1, "label": "people", "color": 1], ["id": 2, "label": "topics", "color": 2]],
            "metrics": ["meetings": list.count, "shownMeetings": list.count, "people": kept.keys.filter { $0.hasPrefix("p:") }.count,
                        "topics": kept.keys.filter { $0.hasPrefix("t:") }.count, "days": days],
            "truncated": ["total": list.count, "shown": list.count]]
  }

  // MARK: pulse

  func pulse() -> [String: Any] {
    let cal = Calendar(identifier: .gregorian)
    let months: [String] = (0..<12).reversed().map { i in
      let d = cal.date(byAdding: .month, value: -i, to: now) ?? now
      let c = cal.dateComponents([.year, .month], from: d)
      return String(format: "%04d-%02d", c.year!, c.month!)
    }
    func day(_ ago: Int) -> String { DemoSections.day(now.addingTimeInterval(-Double(ago) * 86_400)) }
    func item(_ id: String, _ m: [Int], last: Int, first: String, sources: [String: Int], why: String?) -> [String: Any] {
      let recent = Double(m.suffix(2).reduce(0, +)) / 2, before = Double(m.dropLast(2).suffix(6).reduce(0, +)) / 6
      var o: [String: Any] = ["id": id, "name": name(id), "link": "suslik://person/\(id)", "months": m, "recentPerMonth": recent, "beforePerMonth": (before * 10).rounded() / 10,
                              "lately": min(14, m.last ?? 0), "last": day(last), "first": first, "sources": sources]
      if let why { o["why"] = why }
      return o
    }
    let rising = [
      item("p_jan", [0, 0, 0, 0, 0, 0, 0, 1, 2, 6, 11, 9], last: 1, first: "2026-06-02", sources: ["telegram": 31, "meetings": 2], why: "10.0 active days a month lately, new this year"),
      item("p_priya", [0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 5, 6], last: 3, first: "2026-09-14", sources: ["email": 12, "meetings": 1], why: "5.5 active days a month lately, new this year"),
      item("p_lena", [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 4], last: 6, first: "2026-10-08", sources: ["email": 6, "meetings": 1], why: "3.5 active days a month lately, new this year"),
      item("p_ravi", [0, 0, 0, 0, 1, 0, 0, 1, 0, 2, 4, 5], last: 2, first: "2026-04-21", sources: ["email": 9, "telegram": 4, "meetings": 2], why: "4.5 active days a month lately, 0.5 before"),
    ]
    let fading = [
      item("p_andrey", [9, 8, 7, 8, 6, 7, 7, 8, 6, 2, 1, 0], last: 34, first: "2014-01-01", sources: ["telegram": 1200, "email": 3, "meetings": 6], why: "7.0 active days a month before, 1.0 lately"),
      item("p_camille", [4, 5, 3, 4, 3, 4, 2, 3, 1, 1, 0, 0], last: 47, first: "2019-01-01", sources: ["telegram": 212], why: "3.2 active days a month before, 0.5 lately"),
      item("p_tennis", [6, 5, 6, 4, 5, 6, 4, 3, 2, 0, 0, 0], last: 62, first: "2024-01-01", sources: ["telegram": 98], why: "4.0 active days a month before, 0.0 lately"),
    ]
    let lately = [
      item("p_marcus", [12, 10, 14, 11, 13, 12, 15, 14, 16, 17, 18, 13], last: 0, first: "2016-01-01", sources: ["telegram": 3238, "meetings": 9], why: nil),
      item("p_ivan", [8, 9, 7, 10, 9, 8, 9, 11, 10, 9, 10, 7], last: 9, first: "2015-01-01", sources: ["telegram": 2104], why: nil),
      item("p_anna", [2, 3, 4, 3, 5, 4, 6, 5, 6, 7, 8, 6], last: 1, first: "2021-01-01", sources: ["telegram": 420, "email": 31, "meetings": 2], why: nil),
      item("p_jan", [0, 0, 0, 0, 0, 0, 0, 1, 2, 6, 11, 9], last: 1, first: "2026-06-02", sources: ["telegram": 31, "meetings": 2], why: nil),
      item("p_olga", [5, 6, 4, 5, 6, 5, 4, 6, 5, 4, 5, 3], last: 9, first: "2017-01-01", sources: ["telegram": 701], why: nil),
      item("p_ravi", [0, 0, 0, 0, 1, 0, 0, 1, 0, 2, 4, 5], last: 2, first: "2026-04-21", sources: ["email": 9, "telegram": 4, "meetings": 2], why: nil),
      item("p_vera", [1, 2, 1, 1, 2, 1, 1, 2, 1, 2, 1, 2], last: 11, first: "2012-01-01", sources: ["telegram": 160], why: nil),
    ]
    return ["view": "pulse", "months": months, "asOf": ["telegram": day(8), "email": day(1), "meetings": day(1)], "today": day(0),
            "fading": fading, "rising": rising, "lately": lately, "top": Array(lately.prefix(3)),
            "counts": ["people": 214, "fading": fading.count, "rising": rising.count, "lately": lately.count]]
  }

  // MARK: health and issues (feature: graphs.debug)

  /// [off]: the graph sources whose module is off (Telegram's chats and groups while its history is not imported): as
  /// the server (jagajaga/suslik #29) gives them, `status: "off"`, with no warning and no issue.
  func health(off: Set<String> = []) -> [String: Any] {
    let iso = ISO8601DateFormatter()
    func at(_ daysAgo: Double) -> String { iso.string(from: now.addingTimeInterval(-daysAgo * 86_400)) }
    let telegramEnd = DemoSections.day(now.addingTimeInterval(-8 * 86_400))
    func source(_ id: String, _ label: String, ns: Int, ep: Int, newest: Double, write: Double, every: Double?, w24: Int, w7: Int, status: String) -> [String: Any] {
      ["id": id, "label": label, "namespaces": ns, "episodes": ep, "newest": at(newest), "lastWrite": at(write), "ageDays": write, "dataAgeDays": newest,
       "expectEveryDays": every as Any? ?? NSNull(), "written24h": w24, "written7d": w7, "status": off.contains(id) ? "off" : status]
    }
    return [
      "view": "health", "generatedAt": at(0),
      "totals": ["namespaces": 1_204, "episodes": 21_870, "entities": 46_310, "linkedEntities": 1_120, "facts": 64_905, "entitiesWithoutFacts": 9_870],
      "sources": [
        source("telegram", "Telegram chats", ns: 148, ep: 13_402, newest: 8, write: 0.2, every: 2, w24: 2, w7: 2, status: "stale"),
        source("groups", "Telegram groups", ns: 41, ep: 2_910, newest: 7.9, write: 0.2, every: 2, w24: 3, w7: 3, status: "stale"),
        source("email", "Email", ns: 980, ep: 4_620, newest: 0.9, write: 0.7, every: 2, w24: 4, w7: 61, status: "ok"),
        source("meetings", "Recorded meetings", ns: 1, ep: 394, newest: 1.2, write: 1.1, every: 7, w24: 0, w7: 5, status: "ok"),
        source("assistant", "Suslik's own chat", ns: 1, ep: 410, newest: 0.1, write: 0.1, every: nil, w24: 6, w7: 40, status: "manual"),
        // fed every few hours by its job (notes-incremental); the graph still says manual (it has no cadence of its own)
        source("notes", "Notes and diary", ns: 2, ep: 515, newest: 1, write: 0.1, every: nil, w24: 3, w7: 25, status: "manual"),
        source("other", "Other", ns: 2, ep: 25, newest: 2, write: 2, every: nil, w24: 0, w7: 6, status: "manual"),
      ],
      "dates": ["future": 34, "before1990": 61, "invalidBeforeValid": 3, "undated": 15_402],
      "registry": ["active": 612 - merged.count, "merged": 118 + merged.count,
                   "pendingQuestions": Self.duplicates.filter { !decided.contains(Self.pair($0.0, $0.1)) }.count],
      "network": ["people": 214, "ties": 688, "circles": Self.circles.count],
      "history": ["ended": 9_820, "pastPlans": 1_240],
      "warnings": ([
        ["level": "warn", "source": "telegram", "text": "Telegram chats: 8 days behind (newest data \(telegramEnd), last import \(DemoSections.day(now)))"],
        ["level": "warn", "source": "groups", "text": "Telegram groups: 8 days behind (newest data \(telegramEnd), last import \(DemoSections.day(now)))"],
        ["level": "info", "source": "other", "text": "25 episodes in memory come from none of the sources above"],
      ] as [[String: Any]]).filter { !off.contains($0["source"] as? String ?? "") },
    ]
  }

  func issues(kind: String, off: Set<String> = []) -> [String: Any] {
    let telegramEnd = DemoSections.day(now.addingTimeInterval(-8 * 86_400))
    func link(_ id: String) -> String { "suslik://person/\(id)" }
    func ask(_ prompt: String) -> [String: Any] { ["kind": "ask", "label": "Ask Suslik", "available": true, "prompt": prompt] }
    var items: [[String: Any]] = []
    for (id, label) in [("telegram", "Telegram chats"), ("groups", "Telegram groups")] where !off.contains(id) {
      items.append(["id": "stale_source:\(id)", "kind": "stale_source", "severity": "high", "score": 8,
                    "title": "\(label): nothing newer than \(telegramEnd) (8 days)",
                    "detail": "last write \(DemoSections.day(now)), newest data \(telegramEnd); expected every 2 days",
                    "subject": ["type": "source", "id": id, "label": label, "newest": telegramEnd],
                    "actions": [ask("The graph has nothing from \(label) newer than \(telegramEnd). Why is the import not bringing new data?")]])
    }
    for (id, why, ties, what) in [("p_question", "named like a question", 12, "junk"), ("p_tennis", "its own chat calls it a bot", 3, "bot")]
    where renamed[id] == nil && !notPeople.contains(id) {
      let n = name(id)
      items.append(["id": "junk_person:\(id)", "kind": "junk_person", "severity": ties > 5 ? "high" : "medium", "score": ties,
                    "title": "«\(n)» is listed as a person", "detail": "\(why); linked to \(EnglishCount.of(ties, "person", "people")) in your network",
                    "subject": ["type": "person", "id": id, "name": n, "link": link(id)],
                    "actions": [["kind": "open", "label": "Open", "link": link(id), "available": true],
                                ["kind": "not_person", "label": "Not a person", "available": true, "method": "POST",
                                 "path": "/api/v1/meetings/v1/people/\(id)/not-person", "body": ["what": what]],
                                ["kind": "rename", "label": "Rename", "available": true, "method": "POST",
                                 "path": "/api/v1/meetings/v1/people/\(id)/rename", "body": ["name": n], "input": "name"],
                                ask("«\(n)» (\(id)) in my people registry is not a real person. What is it, and how should we clean it up?")]])
    }
    for (a, b, why) in Self.duplicates where !decided.contains(Self.pair(a, b)) {
      items.append(["id": "duplicate:\(a)+\(b)", "kind": "duplicate", "severity": "medium", "score": 2.5,
                    "title": "«\(name(a))» and «\(name(b))» may be one person", "detail": why,
                    "subject": ["type": "pair", "a": ["id": a, "name": name(a), "link": link(a)], "b": ["id": b, "name": name(b), "link": link(b)]],
                    "actions": [["kind": "open", "label": "Open", "link": link(a), "available": true],
                                ["kind": "open", "label": "Open", "link": link(b), "available": true],
                                ["kind": "merge", "label": "Same person", "available": true, "method": "POST",
                                 "path": "/api/v1/meetings/v1/people/\(a)/same", "body": ["other": b]],
                                ["kind": "different", "label": "Different people", "available": true, "method": "POST",
                                 "path": "/api/v1/meetings/v1/people/\(a)/different", "body": ["other": b]]]])
    }
    for (ns, episodes, suggested) in [("tgchat_1000000041", 41, nil as String?), ("tgchat_1000000017", 17, "Climbing Thursdays")] {
      items.append(["id": "unnamed_group:\(ns)", "kind": "unnamed_group", "severity": "medium", "score": episodes,
                    "title": "A group has no name",
                    "detail": suggested.map { "\(EnglishCount.of(episodes, "memory", "memories")); the Telegram notes call it «\($0)»" } ?? "\(EnglishCount.of(episodes, "memory", "memories")); no title found in the Telegram notes either",
                    "subject": ["type": "group", "ns": ns, "name": NSNull(), "suggestedName": suggested as Any? ?? NSNull()],
                    "actions": [["kind": "name", "label": "Name it", "available": false, "why": "only the web People page can name a group for now"],
                                ask("The Telegram group \(ns) has no name in my roster. What is it?")]])
    }
    items.append(["id": "stray_namespace:default", "kind": "stray_namespace", "severity": "medium", "score": 6,
                  "title": "6 memories outside any chat", "detail": "last written \(DemoSections.day(now.addingTimeInterval(-2 * 86_400))): a call summary and two corrections",
                  "subject": ["type": "namespace", "ns": "default", "episodes": 6, "examples": ["Call summary: item 1", "Correction: Jan's surname"]],
                  "actions": [ask("Memory has 6 entries outside any chat. Where should they live?")]])
    // Facts with dates that cannot be right, with the owner's three answers (graph-tools date_issue).
    let soon = DemoSections.day(now.addingTimeInterval(12 * 86_400)), sooner = DemoSections.day(now.addingTimeInterval(3 * 86_400))
    for (uuid, fact, start, end, place) in [
      ("6a1f0c2e-7d3b-4e5f-9a10-2b3c4d5e6f01", "Jan and Anna rent the boat at the harbour for the weekend", soon, sooner as String?, "Weekend trip"),
      // only recent contradictions are asked about (a plan dated ahead is no error; an old one is history already)
      ("6a1f0c2e-7d3b-4e5f-9a10-2b3c4d5e6f02", "The team offsite moved from Friday to Thursday",
       DemoSections.day(now.addingTimeInterval(-5 * 86_400)), DemoSections.day(now.addingTimeInterval(-9 * 86_400)) as String?, "Kick-off meeting"),
    ] where !factsDone.contains(uuid) {
      let why = end != nil ? "it ends before it starts" : "it is dated more than a year ahead"
      let path = "/api/v1/graphs/facts/\(uuid)/"
      items.append(["id": "bad_date:\(uuid)", "kind": "bad_date", "severity": "low", "score": 0,
                    "title": fact, "detail": "\(why); in \(place)",
                    "subject": ["type": "fact", "uuid": uuid, "fact": fact, "validAt": start, "invalidAt": end as Any? ?? NSNull(),
                                "problem": end != nil ? "ends_before_start" : "far_future",
                                "place": ["ns": "tg_1", "kind": "chat", "name": place]],
                    "actions": [["kind": "fix_date", "label": "Fix date", "available": true, "method": "POST", "path": path + "date",
                                 "body": ["date": start], "input": "date"],
                                ["kind": "remove", "label": "Remove", "available": true, "method": "POST", "path": path + "remove", "body": [:] as [String: Any]],
                                ["kind": "fine", "label": "Keep as is", "available": true, "method": "POST", "path": path + "fine", "body": [:] as [String: Any]],
                                ask("This fact in my memory has a wrong date (\(why)): «\(fact)». What is the right date?")]])
    }
    let kinds = kind == "all" ? GraphIssues.allKinds : kind.split(separator: ",").map(String.init)
    let shown = items.filter { kinds.contains($0["kind"] as! String) }
    var counts: [String: Int] = [:]
    for i in shown { counts[i["kind"] as! String, default: 0] += 1 }
    return ["view": "issues", "kinds": GraphIssues.allKinds, "counts": counts, "items": shown, "truncated": ["total": shown.count, "shown": shown.count]]
  }

  // MARK: routing

  /// GET api/v1/graphs[/<view>[/<id>]].
  func route(_ p: [String], q: (String) -> String?, off: Set<String> = []) throws -> Any {
    func int(_ k: String, _ d: Int, _ r: ClosedRange<Int>) throws -> Int {
      guard let s = q(k) else { return d }
      guard let n = Int(s) else { throw GatewayError(status: 400, message: "'\(k)' must be a number") }
      return min(r.upperBound, max(r.lowerBound, n))
    }
    switch p.count > 1 ? p[1] : "" {
    case "": return ["enabled": true, "maxNodes": 80, "maxNetworkNodes": GraphQuery.networkLimit, "circleRename": true,
                     "views": ["network", "person", "path", "meetings", "pulse", "health", "issues"], "issueKinds": GraphIssues.allKinds]
    case "network": return network(limit: try int("limit", 60, 10...GraphQuery.networkLimit))
    case "person" where p.count == 3: return try person(p[2], limit: try int("limit", 40, 5...80))
    case "path":
      guard let to = q("to"), !to.isEmpty else { throw GatewayError(status: 400, message: "'to' is required") }
      return try path(to: to, from: q("from"), limit: try int("limit", 30, 5...80))
    case "meetings": return meetings(days: try int("days", 60, 7...730), limit: try int("limit", 60, 10...80))
    case "pulse": return pulse()
    case "health": return health(off: off)
    case "issues": return issues(kind: q("kind") ?? "all", off: off)
    default: throw GatewayError(status: 404, message: "No graph view '\(p.dropFirst().joined(separator: "/"))'")
    }
  }

  /// POST …/people/<id>/same|different {other}: answered here, and gone from the issues (the same person: the other
  /// record is merged into this one and leaves the graph).
  mutating func decide(_ id: String, other: String, same: Bool) {
    decided.insert(Self.pair(id, other))
    if same { merged.insert(other) }
  }
  func knows(_ id: String) -> Bool { Self.people.contains { $0.id == id } }
}
