import Foundation
import Testing
@testable import SuslikKit

/// Circles with semantic zoom, lines and names (2026-11-19 late; the design notes §5 "Circles: worlds, ranks,
/// ties and names"): what is read, who shows at which zoom, which lines, where everyone goes, and the rename.
/// feature: graphs.circles.zoom, graphs.circles.lines, graphs.circles.names
@Suite struct GraphRevealTests {
  static let circles = """
  {"view":"network","layout":"contexts","title":"Your circles","nodes":[
   {"id":"p_a","kind":"person","label":"Ann","name":"Ann","group":0,"weight":0.9,"rank":1,"flags":["bridge"],
    "meta":{"circle":0,"circles":[0,1],"importance":0.886,"ties":44,"last":"2026-10-02","lead":true}},
   {"id":"p_b","kind":"person","label":"Bob","name":"Bob","group":1,"weight":0.5,"rank":0.5,"meta":{"circle":1,"importance":2,"ties":3}},
   {"id":"p_c","kind":"person","label":"Cy","name":"Cy","group":1,"weight":0.4,"rank":0,"meta":{"circle":1}}],
  "edges":[{"source":"p_a","target":"p_b","weight":0.7,"kinds":["group"],"strength":"strong","rank":0.5,"bridge":true,
            "evidence":[{"kind":"group","strength":"strong","count":1,"title":"Chat","members":10}]},
           {"source":"p_b","target":"p_c","weight":0.3,"kinds":["attended"],"strength":"strong","rank":0}],
  "groups":[{"id":0,"circle":0,"key":"org:org-a.example","label":"Org A","title":"Org A","kind":"org","size":59,"color":0,
             "members":["p_a","p_gone"],"leads":["p_a"],"last":"2026-11-19","placeLabel":"Org A","nameSource":"generated","generatedName":"Org A",
             "merged":[{"title":"Group 1","kind":"group","reason":"workplace","members":13},{"title":"","reason":"event"}],
             "meetings":[{"id":"m1","title":"Team weekly","date":"2026-11-17","link":"suslik://meeting/m1"}]},
            {"id":1,"circle":1,"key":"tgchat_1","label":"Close friends","title":"Группа 1_","kind":"group","size":2,"color":1,
             "nameSource":"owner","generatedName":"Friends","placeLabel":"Группа 1"}],
  "dropped":[{"title":"33","kind":"group","reason":"unnamed","members":7},{"title":"ЛеТнИй 2030 сЛёТ","kind":"group","reason":"event","members":13}],
  "metrics":{"people":3,"circles":2},"truncated":{"total":3,"shown":3}}
  """

  @Test func readsRanksTiesAndNames() throws {
    let a = try GraphAnswer.parse(Data(Self.circles.utf8))
    #expect(a.ranked && a.contexts)
    let ann = try #require(a.node("p_a"))
    #expect(ann.rank == 1 && ann.meta.lead && ann.meta.importance == 0.886 && ann.meta.last == "2026-10-02" && ann.meta.circles == [0, 1])
    #expect(a.node("p_b")?.meta.importance == 1, "clamped to 0...1")
    #expect(a.node("p_c")?.meta.lead == false)
    #expect(a.edges[0].bridge && a.edges[0].rank == 0.5 && !a.edges[1].bridge)
    let g = a.groups[0]
    #expect(g.key == "org:org-a.example" && g.title == "Org A" && g.nameSource == "generated" && g.generatedName == "Org A" && g.renamable)
    #expect(g.members == ["p_a", "p_gone"] && g.leads == ["p_a"] && g.last == "2026-11-19")
    #expect(g.merged.map(\.title) == ["Group 1"] && g.merged[0].reason == "workplace" && g.merged[0].members == 13)
    #expect(g.meetings.map(\.link) == ["suslik://meeting/m1"])
    #expect(a.groups[1].title == "Группа 1_" && a.groups[1].nameSource == "owner")
    #expect(a.dropped.map(\.reason) == ["unnamed", "event"] && a.dropped[0].members == 7)
    // Members beyond the answer's limit have no node: only those on the graph are listed.
    #expect(a.members(of: 0) == ["p_a"])
    #expect(a.ownMembers(of: 1) == ["p_b", "p_c"])
    #expect(a.revealOrder == ["p_a", "p_b", "p_c"])
    // An older answer: nothing ranked, nothing renamable.
    let old = try GraphAnswer.parse(Data(GraphsTests.network.utf8))
    #expect(!old.ranked && old.groups.allSatisfy { !$0.renamable } && old.dropped.isEmpty && old.edges.allSatisfy { !$0.bridge })
  }

  // MARK: reveal by rank

  /// The fitted picture holds about one person per 120 pt square: ≈30 in a big window, fewer in a small one.
  @Test func theBaseFollowsTheWindow() {
    #expect(GraphReveal.baseCount(CGSize(width: 900, height: 640)) == 30)
    #expect(GraphReveal.baseCount(CGSize(width: 1300, height: 800)) == 30)
    #expect(GraphReveal.baseCount(CGSize(width: 520, height: 560)) == 20)
    #expect(GraphReveal.baseCount(CGSize(width: 200, height: 200)) == GraphReveal.minBase)
  }

  /// At the fitted zoom exactly the first [base] by rank show (each circle's leads among them); person k shows from
  /// √((k + 1) / base); zooming in only adds people, zooming out hides them again.
  @Test(arguments: [30, 20, 12])
  func peopleShowByRank(base: Int) async throws {
    let a = try await DemoBackend(wordDelay: 0).graph(.network(limit: GraphQuery.networkLimit))
    #expect(a.ranked && a.nodes.count > 100, "the demo has worlds to zoom into: \(a.nodes.count)")
    let at = GraphReveal.revealScales(a, base: base)
    let order = a.revealOrder
    let fitted = GraphReveal.visible(at, zoom: 1)
    let leads = Set(a.nodes.filter(\.meta.lead).map(\.id))
    #expect(leads.count == 16, "two per world")
    #expect(fitted == Set(order.prefix(base)).union(leads), "base \(base): \(fitted.count) shown")
    for (k, id) in order.enumerated() where k >= base && !leads.contains(id) {
      #expect(abs(at[id]! - ((Double(k) + 1) / Double(base)).squareRoot()) < 1e-9, "\(id) at \(at[id]!)")
    }
    var before = fitted
    for z in stride(from: 1.1, through: 4.0, by: 0.3) {
      let now = GraphReveal.visible(at, zoom: z)
      #expect(now.isSuperset(of: before), "zooming in to \(z) hid someone")
      let byRank = Set(order.prefix(min(order.count, Int((Double(base) * z * z + 1e-6).rounded(.down)))))
      #expect(now == byRank.union(leads), "zoom \(z): \(now.count)")
      before = now
    }
    #expect(GraphReveal.visible(at, zoom: 1) == fitted, "zoomed back out: the same picture")
    // Forced: a focused circle's people, the picked one's neighbours show whatever the zoom.
    let last = try #require(order.last)
    #expect(GraphReveal.visible(at, zoom: 1, forced: [last, "p_nobody"]) == fitted.union([last]))
  }

  /// A lead ranked late still shows fitted; an answer without ranks shows everyone at once.
  @Test func leadsAlwaysShowAndUnrankedShowsAll() {
    let nodes = (0..<10).map { i in
      GraphNode(id: "p_\(i)", kind: .person, label: "\(i)", rank: 1 - Double(i) / 9).with(lead: i == 9)
    }
    let a = GraphAnswer(view: "network", title: "", nodes: nodes, edges: [])
    let at = GraphReveal.revealScales(a, base: 3)
    #expect(at["p_9"] == 1 && at["p_2"] == 1 && at["p_3"]! > 1)
    #expect(GraphReveal.visible(at, zoom: 1) == ["p_0", "p_1", "p_2", "p_9"])
    let flat = GraphAnswer(view: "network", title: "", nodes: nodes.map { var n = $0; n.rank = nil; return n }, edges: [])
    #expect(!flat.ranked && GraphReveal.revealScales(flat, base: 3).values.allSatisfy { $0 == 1 })
  }

  // MARK: lines

  static func line(_ s: String, _ t: String, _ w: Double, bridge: Bool = false, strong: Bool = true) -> GraphEdge {
    GraphEdge(source: s, target: t, weight: w, strong: strong, bridge: bridge)
  }

  static func ranked(_ ids: [String], _ edges: [GraphEdge]) -> GraphAnswer {
    let nodes = ids.enumerated().map { i, id in GraphNode(id: id, kind: .person, label: id, rank: 1 - Double(i) / Double(max(1, ids.count - 1))) }
    return GraphAnswer(view: "network", title: "", nodes: nodes, edges: edges)
  }

  /// Each person keeps their 2 strongest lines fitted, 3 zoomed in, 4 from 3×; a line shows when it is among the
  /// strongest of either end; equal weights go to the end revealed first.
  @Test func eachPersonKeepsTheirStrongestLines() {
    let a = Self.ranked(["a", "b", "c", "d"], [Self.line("a", "b", 0.9), Self.line("a", "c", 0.8), Self.line("a", "d", 0.7),
                                               Self.line("b", "c", 0.1), Self.line("b", "d", 0.2), Self.line("c", "d", 0.3)])
    let all: Set<String> = ["a", "b", "c", "d"]
    #expect(GraphReveal.lines(a, visible: all, zoom: 1) == ["a→b", "a→c", "a→d", "b→d", "c→d"])
    #expect(GraphReveal.lines(a, visible: all, zoom: 2).count == 6)
    #expect([1.0, 1.59, 1.6, 2.99, 3, 6].map(GraphReveal.linesPerPerson) == [2, 2, 3, 3, 4, 4])
    // Equal weights: to whoever is revealed first (b, c before d); d's own two strongest go elsewhere.
    let eq = Self.ranked(["a", "b", "c", "d", "e", "f"], [Self.line("a", "b", 0.5), Self.line("a", "c", 0.5), Self.line("a", "d", 0.5),
                                                          Self.line("d", "e", 0.9), Self.line("d", "f", 0.8)])
    let shown = GraphReveal.lines(eq, visible: Set(["a", "b", "c", "d", "e", "f"]), zoom: 1)
    #expect(shown == ["a→b", "a→c", "d→e", "d→f"])
    // The picked person's lines all show; a hidden end hides its line; bridges always; a weak tie never.
    #expect(GraphReveal.lines(eq, visible: Set(["a", "b", "c", "d", "e", "f"]), zoom: 1, selected: "a").contains("a→d"))
    #expect(GraphReveal.lines(a, visible: ["a", "b", "c"], zoom: 4) == ["a→b", "a→c", "b→c"])
    let br = Self.ranked(["a", "b", "c", "d"], [Self.line("a", "b", 0.9), Self.line("a", "c", 0.8), Self.line("b", "c", 0.7),
                                               Self.line("a", "d", 0.05, bridge: true), Self.line("b", "d", 0.9, strong: false)])
    let l = GraphReveal.lines(br, visible: ["a", "b", "c", "d"], zoom: 1)
    #expect(l.contains("a→d") && !l.contains("b→d"))
  }

  /// On the demo at every zoom: every line drawn has both ends on screen, and is a bridge, or among the strongest of
  /// one of its ends; everyone keeps as many of their lines as the zoom allows.
  @Test(arguments: [1.0, 1.7, 3.2])
  func linesArePrunedPerPerson(zoom: Double) async throws {
    let a = try await DemoBackend(wordDelay: 0).graph(.network(limit: GraphQuery.networkLimit))
    let vis = GraphReveal.visible(GraphReveal.revealScales(a, base: 30), zoom: zoom)
    let drawn = GraphReveal.lines(a, visible: vis, zoom: zoom)
    let per = GraphReveal.linesPerPerson(zoom)
    let live = a.edges.filter { vis.contains($0.source) && vis.contains($0.target) }
    /// The weight a line needs to be among [id]'s strongest few.
    func bar(_ id: String) -> Double { live.filter { $0.touches(id) }.map(\.weight).sorted(by: >).prefix(per).last ?? 0 }
    for e in a.edges where drawn.contains(e.id) {
      #expect(vis.contains(e.source) && vis.contains(e.target), "\(e.id) drawn with an end hidden")
      #expect(e.bridge || e.weight >= bar(e.source) || e.weight >= bar(e.target), "\(e.id) is no one's strongest")
    }
    for id in vis {
      let mine = live.filter { $0.touches(id) }
      #expect(mine.filter { drawn.contains($0.id) }.count >= min(per, mine.count), "\(id) lost lines")
    }
    #expect(a.edges.contains { $0.bridge } && a.edges.filter { $0.bridge && vis.contains($0.source) && vis.contains($0.target) }.allSatisfy { drawn.contains($0.id) })
    #expect(drawn.count < a.edges.count || zoom > 3, "pruned: \(drawn.count) of \(a.edges.count)")
  }

  // MARK: layout

  /// Everyone gets a place once; two people are at least spacing / (the later of their two reveal zooms) apart, so the
  /// dots shown at any zoom have the same room on screen; a circle's region holds most of its own people.
  @Test func everyoneIsLaidOutOnceWithRoomAtTheirZoom() async throws {
    var answers = [try await DemoBackend(wordDelay: 0).graph(.network(limit: GraphQuery.networkLimit))]
    if let fx = ProcessInfo.processInfo.environment["SUSLIK_GRAPH_FIXTURES"], let d = FileManager.default.contents(atPath: "\(fx)/network.json") {
      answers.append(try GraphAnswer.parse(d))
    }
    for a in answers {
      let started = Date()
      let l = GraphLayout.make(a)
      let ms = Int(Date().timeIntervalSince(started) * 1000)
      #expect(l == GraphLayout.make(a), "the same every time")
      #expect(Set(l.points.keys) == Set(a.nodes.map(\.id)))
      let at = GraphReveal.revealScales(a, base: GraphReveal.layoutBase)
      var tight = 0, worst = Double.infinity
      for (i, n) in a.nodes.enumerated() {
        for m in a.nodes[(i + 1)...] {
          let p = l.points[n.id]!, q = l.points[m.id]!
          let need = Double(GraphLayout.spacing) / max(at[n.id]!, at[m.id]!)
          let d = Double(hypot(p.x - q.x, p.y - q.y))
          worst = min(worst, d / need)
          if d < need * 0.9 { tight += 1 }
          #expect(d >= Double(GraphLayout.radius(n) + GraphLayout.radius(m)) - 0.5, "\(n.id) and \(m.id) overlap")
        }
      }
      print("worlds layout: \(a.nodes.count) people in \(ms) ms, box \(Int(l.bounds.width))×\(Int(l.bounds.height)), tightest pair \(String(format: "%.2f", worst)) of its spacing, \(tight) pairs under 90%")
      #expect(tight * 100 <= a.nodes.count, "\(tight) pairs closer than 90% of the room they need")
      for g in a.groups {
        let own = a.ownMembers(of: g.circleId)
        guard own.count >= 3, let r = l.discs[g.circleId] else { continue }
        let inside = own.filter { hypot(l.points[$0]!.x - r.centre.x, l.points[$0]!.y - r.centre.y) <= r.radius }
        #expect(inside.count * 100 >= own.count * 80, "\(g.label): \(inside.count) of \(own.count) inside its region")
      }
    }
  }

  // MARK: names

  /// His name for a circle goes to the gateway and shows at once; null gives it back its generated name; too long or
  /// keyless is refused before anything is sent.
  @Test func aRenameIsSentAndSticks() async throws {
    let rec = RecordingCircles()
    let n = try await rec.renameCircle(key: "org:org-a.example", name: "  Org A   crew ")
    #expect(rec.sent.map(\.path) == ["api/v1/graphs/circles/org:org-a.example/name"] && rec.sent[0].method == "PUT")
    #expect(rec.sent[0].body["name"] as? String == "Org A crew")
    #expect(n.label == "Org A crew" && n.nameSource == "owner")
    _ = try await rec.renameCircle(key: "tgchat_1", name: "   ")
    #expect(rec.sent[1].body["name"] is NSNull, "blank: back to the generated name")
    await #expect(throws: GatewayError.self) { _ = try await rec.renameCircle(key: "k", name: String(repeating: "x", count: 41)) }
    await #expect(throws: GatewayError.self) { _ = try await rec.renameCircle(key: "", name: "x") }
    #expect(rec.sent.count == 2)

    // The demo keeps it as the gateway does: his name wins, the generated one stays known, null restores it.
    let demo = DemoBackend(wordDelay: 0)
    let before = try await demo.graph(.network(limit: GraphQuery.networkLimit))
    let g = try #require(before.groups.first { $0.key == "org:org-a.example" })
    #expect(g.label == "Org A" && g.nameSource == "generated" && g.title == "Org A")
    let renamed = try await demo.renameCircle(key: "org:org-a.example", name: "Old job")
    #expect(renamed.label == "Old job" && renamed.generatedName == "Org A")
    let local = before.renamed(renamed)
    #expect(local.groups.first { $0.key == "org:org-a.example" }?.label == "Old job" && local.groups.first { $0.key == "org:org-a.example" }?.nameSource == "owner")
    let after = try await demo.graph(.network(limit: GraphQuery.networkLimit))
    #expect(after.groups.first { $0.key == "org:org-a.example" }.map { ($0.label, $0.nameSource) } ?? ("", nil) == ("Old job", "owner"))
    let back = try await demo.renameCircle(key: "org:org-a.example", name: nil)
    #expect(back.label == "Org A" && back.nameSource == "generated")
    #expect(try await demo.graph(.network(limit: GraphQuery.networkLimit)).groups.first { $0.key == "org:org-a.example" }?.label == "Org A")
    await #expect(throws: GatewayError.self) { _ = try await demo.renameCircle(key: "tgchat_none", name: "x") }
  }

  /// The circles ask for everyone the gateway ranks.
  @Test func circlesAskForEveryone() {
    #expect(GraphQuery.network(limit: GraphQuery.networkLimit).query.map(\.value) == ["250"])
  }
}

/// Answers a rename as the gateway does, and records what it was sent.
final class RecordingCircles: SectionsBackend, @unchecked Sendable {
  var sent: [(method: String, path: String, body: [String: Any])] = []
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    let b = (try? JSONSerialization.jsonObject(with: body ?? Data())) as? [String: Any] ?? [:]
    sent.append((method, path, b))
    let name = b["name"] as? String
    let key = path.components(separatedBy: "/")[4]
    return try JSONSerialization.data(withJSONObject: ["key": key, "label": name ?? "Generated", "nameSource": name == nil ? "generated" : "owner",
                                                       "generatedName": "Generated", "placeLabel": "Place"])
  }
}

extension GraphNode {
  func with(lead: Bool) -> GraphNode { var n = self; n.meta.lead = lead; return n }
}
