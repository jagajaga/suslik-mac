import Foundation
import Testing
@testable import SuslikKit

/// The Graphs section's answers, errors, fixes and layouts. feature: graphs, graphs.debug
@Suite struct GraphsTests {
  static func data(_ s: String) -> Data { Data(s.utf8) }

  // The gateway's answers as the spec showed them, trimmed, with invented names and ids.
  static let network = """
  {"view":"network","title":"Your circles","nodes":[
   {"id":"p_1000000005","kind":"person","label":"K.L.M.","name":"K.L.M.","group":0,"weight":1,"subtitle":"G.H.J.","detail":"links circles 1, 2, 3, 4, 5, 6",
    "link":"suslik://person/p_1000000005","flags":["bridge"],"meta":{"circle":0,"ties":80,"betweenness":0.15}},
   {"id":"p_1000000007","kind":"person","label":"Ю.Я.","name":"Ю.Я.","group":0,"weight":0.75,"link":"suslik://person/p_1000000007","meta":{"circle":0,"ties":60}},
   {"id":"p_1000000004","kind":"person","label":"X.Y.","name":"X.Y.","group":-1,"weight":0.3,"meta":{"circle":9}},
   {"id":"p_1000000005","kind":"person","label":"dup","name":"dup","group":3}],
  "edges":[{"source":"p_1000000007","target":"p_1000000005","weight":0.7,"kinds":["fact","group"],"detail":"20 facts in group «Ж.З.И.»",
    "evidence":[{"kind":"fact","count":20,"place":{"ns":"tgchat_1000000003","kind":"group","name":"Ж.З.И."}},{"kind":"group","count":1,"place":{"ns":"tgchat_1000000002","kind":"group","name":"Q.R.S."}}]},
   {"source":"p_1000000007","target":"p_gone","weight":0.5},
   {"source":"p_1000000004","target":"p_1000000004","weight":0.5}],
  "groups":[{"id":0,"label":"G.H.J.","size":50,"shown":3,"places":[{"ns":"tgchat_1000000001","kind":"group","name":"G.H.J."}],"top":["p_1000000005"],"color":0},
            {"id":9,"label":"small","size":25,"color":-1}],
  "bridges":[{"id":"p_1000000005","name":"K.L.M.","score":0.15,"circles":[0,1,2]}],
  "metrics":{"people":400,"ties":1200,"circles":12,"modularity":0.6},"truncated":{"total":400,"shown":8},
  "cachedAt":"2026-11-19T05:00:00.000Z","stale":false,"futureField":{"x":1}}
  """

  @Test func readsAGraphAnswer() throws {
    let a = try GraphAnswer.parse(Self.data(Self.network))
    #expect(a.view == "network")
    // An id once (the first wins); ties to a dot not drawn, or to itself, are dropped.
    #expect(a.nodes.map(\.id) == ["p_1000000005", "p_1000000007", "p_1000000004"])
    #expect(a.nodes[0].label == "K.L.M.")
    #expect(a.edges.count == 1)
    let n = a.nodes[0]
    #expect(n.isBridge && n.meta.ties == 80 && n.meta.circle == 0 && n.personId == "p_1000000005")
    #expect(a.edges[0].evidence.map(\.count) == [20, 1])
    #expect(a.edges[0].evidence[0].place?.name == "Ж.З.И.")
    #expect(a.groups.count == 2 && a.groups[1].color == -1)
    #expect(a.total == 400 && a.shown == 8 && a.metrics["circles"] == 12)
    #expect(a.bridges.first?.circles == [0, 1, 2])
    #expect(a.group(of: a.nodes[1])?.label == "G.H.J.")
    #expect(a.neighbours(of: "p_1000000005") == ["p_1000000007"])
  }

  @Test func readsAPath() throws {
    let a = try GraphAnswer.parse(Self.data("""
    {"view":"path","title":"How you know K.L.M.","nodes":[
     {"id":"p_1000000001","kind":"you","label":"You","name":"Y.O.","group":0,"weight":1,"focus":true,"pin":[-0.82,0]},
     {"id":"p_1000000005","kind":"person","label":"K.L.M.","name":"K.L.M.","group":0,"weight":1,"focus":true,"pin":[0.82,0]},
     {"id":"ns:tg_100004","kind":"place","label":"K.L.M.","group":2,"weight":0.5,"place":{"ns":"tg_100004","kind":"chat","name":"K.L.M.","person":"p_1000000005"}},
     {"id":"p_1000000007","kind":"person","label":"Ю.Я.","group":1,"weight":1,"subtitle":"mutual contact","flags":["mutual"]}],
     "edges":[{"source":"ns:tg_100004","target":"p_1000000001","weight":0.085,"kinds":["chat"]}],
     "subject":{"id":"p_1000000005","name":"K.L.M.","link":"suslik://person/p_1000000005"},"source":{"id":"p_1000000001","name":"Y.O.","you":true},
     "summary":{"direct":true,"places":[{"ns":"tg_100004","kind":"chat","name":"K.L.M.","person":"p_1000000005"}],"mutual":["p_1000000007"],"mutualTotal":70,"chain":null},
     "groups":[{"id":0,"label":"you and them","color":0}]}
    """))
    #expect(a.nodes[0].pin == GraphPoint(-0.82, 0) && a.nodes[0].kind == .you && a.nodes[0].focus)
    #expect(a.nodes[2].kind == .place && a.nodes[2].personId == "p_1000000005")
    #expect(a.sourceIsYou && a.subject?.id == "p_1000000005")
    #expect(a.summary?.direct == true && a.summary?.mutualTotal == 70 && a.summary?.chain == nil && a.summary?.mutual == ["p_1000000007"])
  }

  @Test func readsPulseHealthAndIssues() throws {
    let p = try PulseAnswer.parse(Self.data("""
    {"view":"pulse","months":["2025-12","2026-01"],"asOf":{"meetings":"2026-11-17","telegram":"2026-11-11","email":"2026-11-18"},"today":"2026-11-19",
     "fading":[{"id":"p_1000000004","name":"X.Y.","months":[11,1],"recentPerMonth":1,"beforePerMonth":7,"lately":0,"last":"2026-10-02","sources":{"telegram":1200},"why":"7.0 …"}],
     "rising":[],"lately":[],"top":[],"counts":{"people":400,"fading":6}}
    """))
    #expect(p.fading.first?.months == [11, 1] && p.fading.first?.beforePerMonth == 7 && p.fading.first?.sources["telegram"] == 1200)
    // Telegram's data ends eight days before today: its people look quieter than they are.
    #expect(p.lagging().map(\.source) == ["telegram"])

    let h = try GraphHealth.parse(Self.data("""
    {"view":"health","totals":{"facts":123456},"sources":[{"id":"telegram","label":"Telegram chats","episodes":12345,"newest":"2026-11-11T08:00:00Z",
     "lastWrite":"2026-11-19T05:00:00Z","expectEveryDays":2,"dataAgeDays":7.9,"status":"stale"},{"id":"notes","status":"manual","expectEveryDays":null}],
     "dates":{"future":100},"registry":null,"warnings":[{"level":"warn","source":"telegram","text":"Telegram chats: newest data 2026-11-11"}]}
    """))
    #expect(h.sources.map(\.isStale) == [true, false] && h.sources[1].expectEveryDays == nil && h.registry == nil && h.totals["facts"] == 123456)
    #expect(h.warnings.first?.source == "telegram")

    var i = try GraphIssues.parse(Self.data("""
    {"view":"issues","kinds":["stale_source","junk_person","duplicate"],"counts":{"junk_person":1,"duplicate":1},"items":[
     {"id":"junk_person:p_1000000006","kind":"junk_person","severity":"high","title":"«Ш.Щ.» is listed as a person","detail":"named like a question",
      "subject":{"type":"person","id":"p_1000000006","name":"Ш.Щ.","link":"suslik://person/p_1000000006"},
      "actions":[{"kind":"open","label":"Open","link":"suslik://person/p_1000000006","available":true},
                 {"kind":"rename","label":"Rename","available":true,"method":"POST","path":"/api/v1/meetings/v1/people/p_1000000006/rename","body":{"name":"Ш.Щ."},"input":"name"},
                 {"kind":"hide","label":"Not a person","available":false,"why":"no 'not a person' state yet"},
                 {"kind":"ask","label":"Ask Suslik","available":true,"prompt":"What is it?"},
                 {"kind":"rename","label":"Rename","available":true,"method":"POST","path":"/api/v1/chats/5/delete","body":{}},
                 {"kind":"teleport","label":"New thing","available":true}],"score":34},
     {"id":"duplicate:p_1000000002+p_1000000003","kind":"duplicate","severity":"medium","title":"…",
      "subject":{"type":"pair","a":{"id":"p_1000000002","name":"U.V."},"b":{"id":"p_1000000003","name":"U.V."}},
      "actions":[{"kind":"merge","label":"Same person","available":true,"method":"POST","path":"/api/v1/meetings/v1/people/p_1000000002/same","body":{"other":"p_1000000003"}}]}],
     "truncated":{"total":2,"shown":2}}
    """))
    let junk = i.items[0]
    guard case .person(let who) = junk.subject else { Issue.record("not a person subject"); return }
    #expect(who.name == "Ш.Щ.")
    // Known kinds with what they need are available; a path outside the people routes, or a kind this app does not
    // know, is shown disabled.
    #expect(junk.actions.map(\.available) == [true, true, false, true, false, false])
    #expect(junk.actions[1].body["name"] == "Ш.Щ." && junk.actions[1].input == "name")
    guard case .pair(let a, let b) = i.items[1].subject else { Issue.record("not a pair"); return }
    #expect(a.id == "p_1000000002" && b.id == "p_1000000003")
    #expect(i.byKind.map(\.kind) == ["junk_person", "duplicate"])
    i.drop("junk_person:p_1000000006")
    #expect(i.count == 1 && i.counts["junk_person"] == 0 && i.total == 1)
  }

  @Test func onlyThePeopleRoutesArePostedTo() {
    #expect(GraphIssue.Action.allowed("/api/v1/meetings/v1/people/p_1000000006/rename"))
    #expect(GraphIssue.Action.allowed("/api/v1/meetings/v1/people/p_1000000002/same"))
    #expect(GraphIssue.Action.allowed("api/v1/meetings/v1/people/p_1000000002/different"))
    #expect(GraphIssue.Action.allowed("/api/v1/meetings/v1/people/p_1000000006/not-person"))
    #expect(!GraphIssue.Action.allowed("/api/v1/meetings/v1/people/p_1000000006/not-person/x"))
    #expect(!GraphIssue.Action.allowed("/api/v1/meetings/v1/people/p_x/../../chats/1/delete"))
    #expect(!GraphIssue.Action.allowed("/api/v1/chats/5/delete"))
    #expect(!GraphIssue.Action.allowed("https://evil.example/api/v1/meetings/v1/people/p_x/same"))
    #expect(!GraphIssue.Action.allowed("/api/v1/meetings/v1/people/p_x/rename?x=1"))
  }

  @Test func errorsSayWhatHappened() throws {
    let body = Self.data(#"{"error":"'Алексей' matches several people","candidates":[{"id":"p_1","name":"Aleksei","hint":"Telegram chat"},{"id":"p_2","name":"Алекс"}]}"#)
    #expect(GraphProblem(GatewayError(status: 409, message: "x", body: body)) == .ambiguous("x", [.init(id: "p_1", name: "Aleksei", hint: "Telegram chat"), .init(id: "p_2", name: "Алекс")]))
    #expect(GraphProblem(GatewayError(status: 501, message: "")) == .notSetUp)
    #expect(GraphProblem(GatewayError(status: 403, message: "")) == .notOwner)
    #expect(GraphProblem(GatewayError(status: 503, message: "")) == .restarting)
    #expect(GraphProblem(GatewayError(status: 502, message: "Graph: boom")) == .failed("Graph: boom"))
    #expect(GraphProblem(GatewayError(status: 404, message: "nope")) == .unknownPerson("nope"))
    #expect(GraphProblem(GatewayError(status: 0, message: "offline")) == .offline("offline"))
    #expect(GraphProblem.restarting.retryable && !GraphProblem.notOwner.retryable)
  }

  @Test func asksTheGatewayTheRightWay() {
    #expect(GraphQuery.person("Ян Новак").path == "api/v1/graphs/person/%D0%AF%D0%BD%20%D0%9D%D0%BE%D0%B2%D0%B0%D0%BA")
    #expect(GraphQuery.person("a/b?c").path == "api/v1/graphs/person/a%2Fb%3Fc")
    #expect(GraphQuery.path(to: "p_1").query.map(\.name) == ["to", "limit"])
    #expect(GraphQuery.path(to: "p_1", from: "p_2").query.map(\.value) == ["p_1", "p_2", "30"])
    #expect(GraphQuery.meetings(days: 14).query.first?.value == "14")
  }

  // MARK: the demo, end to end

  @Test func theDemoAnswersEveryView() async throws {
    let demo = DemoBackend(wordDelay: 0)
    #expect(try await demo.graphsInfo().enabled)
    let net = try await demo.graph(.network())
    // His circles as worlds: named groups, a workplace, a meeting series, ranked people in them, strong ties, bridges.
    #expect(net.contexts && net.ranked && net.nodes.count == 60 && !net.edges.isEmpty && net.edges.contains { $0.bridge } && !net.bridges.isEmpty)
    #expect(net.nodes.contains { $0.isBridge } && net.edges.allSatisfy(\.strong) && net.groups.allSatisfy(\.renamable) && !net.dropped.isEmpty)
    #expect((try await demo.graph(.network(limit: GraphQuery.networkLimit))).nodes.count > 120)
    #expect(net.groups.allSatisfy { $0.kind != nil && !$0.evidence.isEmpty } && net.nodes.allSatisfy { !$0.evidence.isEmpty })
    let person = try await demo.graph(.person("p_marcus"))
    #expect(person.subject?.id == "p_marcus" && person.nodes.first { $0.focus }?.pin == GraphPoint(0, 0))
    let path = try await demo.graph(.path(to: "p_jan"))
    #expect(path.summary?.direct == true && path.nodes.contains { $0.kind == .place } && (path.summary?.mutual.count ?? 0) > 0)
    let meetings = try await demo.graph(.meetings(days: 30))
    #expect(meetings.nodes.contains { $0.kind == .meeting && $0.link == "suslik://meeting/rec_kickoff" })
    #expect(!meetings.nodes.contains { $0.kind == .meeting && ($0.meta.date ?? "") < DemoSections.day(Date().addingTimeInterval(-31 * 86_400)) })
    let pulse = try await demo.graphPulse()
    #expect(!pulse.rising.isEmpty && !pulse.fading.isEmpty && pulse.lagging().map(\.source) == ["telegram"])
    // Telegram imported: its backup is behind (not imported, it is "off": theDemoSaysEachStaleSourceOnce).
    await demo.showConnectHistory("telegram", "importing")
    let health = try await demo.graphHealth()
    #expect(health.sources.contains { $0.isStale })
    let issues = try await demo.graphIssues()
    #expect(Set(issues.items.map(\.kind)) == Set(GraphIssues.allKinds))
  }

  @Test func theDemoSaysWhoAndWhoNot() async throws {
    let demo = DemoBackend(wordDelay: 0)
    // "Anna" is Anna Kovacs and Anna Ko.: which one?
    do { _ = try await demo.graph(.person("Anna")); Issue.record("no 409") } catch {
      guard case .ambiguous(_, let c) = GraphProblem(error) else { Issue.record("\(error)"); return }
      #expect(Set(c.map(\.id)) == ["p_anna", "p_anna2"])
    }
    do { _ = try await demo.graph(.path(to: "Nobody At All")); Issue.record("no 404") } catch {
      #expect(GraphProblem(error) == .unknownPerson("'Nobody At All' is not in the people registry"))
    }
    #expect(try await demo.graph(.person("Lena")).subject?.id == "p_lena")
  }

  /// A fix made offline: queued (kept across a restart), one per problem, gone once sent; only no answer or an
  /// unreachable server waits, a refusal does not.
  @Test func fixesWaitOffline() throws {
    let suite = "graph-fixes-\(UUID().uuidString)"
    let d = try #require(UserDefaults(suiteName: suite))
    defer { d.removePersistentDomain(forName: suite) }
    let mark = GraphIssue.Action(kind: "not_person", label: "Not a person", available: true, method: "POST",
                                 path: "/api/v1/meetings/v1/people/p_1000000006/not-person", body: ["what": "bot"])
    let rename = GraphIssue.Action(kind: "rename", label: "Rename", available: true, method: "POST",
                                   path: "/api/v1/meetings/v1/people/p_1000000007/rename", body: ["name": "X"], input: "name")
    let q = GraphFixQueue(defaults: d)
    q.add(try PendingGraphFix(mark, issue: "junk_person:p_1000000006"))
    q.add(try PendingGraphFix(rename, issue: "junk_person:p_1000000007", input: " Anna "))
    #expect(throws: GatewayError.self) { try PendingGraphFix(rename, issue: "junk_person:p_1000000007", input: "  ") }
    let again = GraphFixQueue(defaults: d)                      // the app restarted
    #expect(again.all.map(\.issueId) == ["junk_person:p_1000000006", "junk_person:p_1000000007"])
    #expect(again.all[0].body == ["what": "bot"] && again.all[1].body == ["name": "Anna"])
    again.add(try PendingGraphFix(mark, issue: "junk_person:p_1000000006"))
    #expect(again.all.count == 2)
    again.remove("junk_person:p_1000000006"); again.remove("junk_person:p_1000000007")
    #expect(GraphFixQueue(defaults: d).all.isEmpty)
    for e: Error in [GatewayError(status: 0, message: "offline"), GatewayError(status: 503, message: ""), URLError(.notConnectedToInternet)] {
      #expect(GraphFixQueue.retryable(e))
    }
    for s in [400, 403, 404, 409] { #expect(!GraphFixQueue.retryable(GatewayError(status: s, message: ""))) }
  }

  /// Same person, different people, rename: posted to the people routes, and the issue is gone afterwards.
  @Test func fixesWork() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let before = try await demo.graphIssues()
    let pair = try #require(before.items.first { $0.id == "duplicate:p_jan+p_jan2" })
    try await demo.graphFix(try #require(pair.actions.first { $0.kind == "merge" }))
    let other = try #require(before.items.first { $0.id == "duplicate:p_anna+p_anna2" })
    try await demo.graphFix(try #require(other.actions.first { $0.kind == "different" }))
    let junk = try #require(before.items.first { $0.id == "junk_person:p_question" })
    let rename = try #require(junk.actions.first { $0.kind == "rename" })
    await #expect(throws: GatewayError.self) { try await demo.graphFix(rename, input: "  ") }
    try await demo.graphFix(rename, input: "Olga's sister")
    // Not a person: one tap (no input), and the bot leaves the problems and the graph.
    let bot = try #require(before.items.first { $0.id == "junk_person:p_tennis" })
    let notPerson = try #require(bot.actions.first { $0.kind == "not_person" })
    #expect(notPerson.available && notPerson.input == nil && notPerson.body["what"] == "bot")
    try await demo.graphFix(notPerson)
    let after = try await demo.graphIssues()
    #expect(!after.items.contains { ["duplicate:p_jan+p_jan2", "duplicate:p_anna+p_anna2", "junk_person:p_question",
                                     "junk_person:p_tennis"].contains($0.id) })
    #expect(!(try await demo.graph(.network())).nodes.contains { $0.id == "p_tennis" })
    // The merged record leaves the graph; the renamed one keeps its new name.
    let net = try await demo.graph(.network())
    #expect(!net.nodes.contains { $0.id == "p_jan2" })
    #expect(try await demo.graph(.person("p_question")).subject?.name == "Olga's sister")
    // A path the app does not post to is refused before it is sent.
    await #expect(throws: GatewayError.self) {
      try await demo.graphFix(GraphIssue.Action(kind: "merge", label: "x", path: "/api/v1/chats/1/delete", body: [:]))
    }
  }

  // MARK: layouts

  @Test func layoutsAreTheSameEveryTime() async throws {
    let demo = DemoBackend(wordDelay: 0)
    for q in [GraphQuery.network(), .person("p_marcus"), .path(to: "p_jan"), .meetings()] {
      let a = try await demo.graph(q)
      #expect(GraphLayout.make(a) == GraphLayout.make(a), "\(q)")
      #expect(Set(GraphLayout.make(a).points.keys) == Set(a.nodes.map(\.id)), "\(q)")
    }
  }

  /// No two dots on top of each other, in every view, and in a big graph of 80 dots and 240 ties.
  @Test func dotsDoNotOverlap() async throws {
    let demo = DemoBackend(wordDelay: 0)
    var answers = [try await demo.graph(.network()), try await demo.graph(.person("p_marcus")), try await demo.graph(.path(to: "p_jan"))]
    answers.append(Self.big(80, 240, circles: true))
    answers.append(Self.big(80, 240, circles: false))
    for a in answers {
      let l = GraphLayout.make(a)
      for (i, n) in a.nodes.enumerated() {
        for m in a.nodes[(i + 1)...] {
          let p = l.points[n.id]!, q = l.points[m.id]!
          let d = hypot(p.x - q.x, p.y - q.y)
          #expect(d >= GraphLayout.radius(n) + GraphLayout.radius(m) - 0.5, "\(a.view): \(n.id) and \(m.id) are \(d) apart")
        }
      }
    }
  }

  static func big(_ n: Int, _ e: Int, circles: Bool) -> GraphAnswer {
    let nodes = (0..<n).map { i in
      GraphNode(id: "p_\(i)", kind: .person, label: "Person \(i)", group: i % 9 - 1, weight: Double(i % 7) / 6,
                meta: .init(circle: circles ? i % 9 : nil))
    }
    var edges: [GraphEdge] = []
    // Every pair once, a stable pseudo-random few of them, until there are [e].
    outer: for i in 0..<n {
      for j in (i + 1)..<n where GraphLayout.unit("\(i)-\(j)", 5) < Double(e) / Double(n * (n - 1) / 2) * 1.3 {
        edges.append(GraphEdge(source: "p_\(i)", target: "p_\(j)", weight: GraphLayout.unit("\(j)-\(i)", 6)))
        if edges.count == e { break outer }
      }
    }
    return GraphAnswer(view: "network", title: "", nodes: nodes, edges: edges)
  }

  @Test func theServersPinsAreKept() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let person = try await demo.graph(.person("p_marcus"))
    #expect(GraphLayout.make(person).points["p_marcus"] == .zero)
    let path = try await demo.graph(.path(to: "p_jan"))
    let l = GraphLayout.make(path)
    let you = try #require(l.points["p_owner"]), them = try #require(l.points["p_jan"])
    #expect(you.x < them.x && you.y == them.y)
    // The places they share above the line, the people they both know below it.
    for n in path.nodes where n.kind == .place { #expect(l.points[n.id]!.y < 0) }
    for n in path.nodes where n.isMutual { #expect(l.points[n.id]!.y > 0) }
  }

  @Test func meetingsGoDownByDateWithTheirLabelsOnTheLeft() async throws {
    let a = try await DemoBackend(wordDelay: 0).graph(.meetings(days: 90))
    let l = GraphLayout.make(a)
    let ms = a.nodes.filter { $0.kind == .meeting }.sorted { l.points[$0.id]!.y < l.points[$1.id]!.y }
    #expect(ms.map { $0.meta.date ?? "" } == ms.map { $0.meta.date ?? "" }.sorted(by: >))
    #expect(Set(ms.map(\.id)) == l.leftLabels)
    for n in a.nodes where n.kind != .meeting { #expect(l.points[n.id]!.x > 0) }
  }

  /// Labels: inside the view, none over another or over a dot, the subjects' always; where they do not fit, left out.
  @Test func labelsTakeTheRoomThereIs() {
    var reqs: [GraphLabels.Request] = []
    for i in 0..<20 {
      let x: Double = 40 + Double(i % 4) * 100
      let y: Double = 20 + Double(i / 4) * 30
      reqs.append(GraphLabels.Request(id: "n\(i)", anchor: CGPoint(x: x, y: y), radius: 6, size: CGSize(width: 70, height: 14),
                                      must: i == 7, priority: Double(i % 5)))
    }
    // A crowd in one corner: they cannot all be named.
    for i in 0..<10 {
      reqs.append(GraphLabels.Request(id: "c\(i)", anchor: CGPoint(x: 30 + Double(i) * 9, y: 160), radius: 4, size: CGSize(width: 60, height: 14)))
    }
    let bounds = CGRect(x: 0, y: 0, width: 420, height: 180)
    let placed = GraphLabels.place(reqs, in: bounds)
    #expect(placed["n7"] != nil)
    let rects = Array(placed)
    for (i, a) in rects.enumerated() {
      #expect(bounds.contains(a.value), "\(a.key)")
      for b in rects[(i + 1)...] { #expect(!a.value.intersects(b.value), "\(a.key) over \(b.key)") }
      for q in reqs where q.id != a.key { #expect(!GraphLabels.circle(q.anchor, q.radius, hits: a.value), "\(a.key) over the dot \(q.id)") }
    }
    #expect(reqs.filter { $0.id.hasPrefix("n") }.allSatisfy { placed[$0.id] != nil })
    #expect(reqs.filter { $0.id.hasPrefix("c") && placed[$0.id] != nil }.count < 5)
  }

  // MARK: evidence (2026-11-19)

  /// What ties two people, as the server says it: strong or weak, with the instances and their links. An older
  /// answer without `strength` reads by kind.
  @Test func readsEvidenceAndStrength() throws {
    let a = try GraphAnswer.parse(Self.data("""
    {"view":"path","title":"How you know Jaan","nodes":[
     {"id":"p_me","kind":"you","label":"You","name":"Y.O.","focus":true,"pin":[-0.82,0]},
     {"id":"p_jaan","kind":"person","label":"Jaan","focus":true,"pin":[0.82,0],
      "evidence":[{"kind":"meeting","strength":"weak","count":7,"date":"2026-11-16","first":"2025-11-22",
                   "items":[{"id":"rec1","title":"Pitch","date":"2026-11-16","link":"suslik://meeting/rec1"}]}]}],
     "edges":[{"source":"p_me","target":"p_jaan","weight":0.1,"strength":"weak",
               "evidence":[{"kind":"meeting","strength":"weak","count":7},{"kind":"fact","strength":"weak","count":6,"place":{"ns":"meetings","kind":"meetings"}}]}],
     "summary":{"direct":false,"places":[],"mutual":[],"mutualTotal":0,"chain":null,
                "directEvidence":[{"kind":"meeting","strength":"weak","count":7}],
                "alsoMentioned":[{"id":"p_theo","name":"Theo Marchetti","link":"suslik://person/p_theo",
                                  "evidence":[{"kind":"meeting","strength":"weak","count":1}]}],"alsoMentionedTotal":28}}
    """))
    let e = try #require(a.edges.first)
    #expect(!e.strong && e.evidence.allSatisfy { !$0.strong })
    let jaan = try #require(a.node("p_jaan"))
    #expect(jaan.evidence.first?.items.first?.link == "suslik://meeting/rec1" && jaan.evidence.first?.first == "2025-11-22")
    let s = try #require(a.summary)
    #expect(!s.direct && s.directEvidence.count == 1 && s.alsoMentioned.map(\.name) == ["Theo Marchetti"] && s.alsoMentionedTotal == 28)
    // An older server: kinds tell the strength.
    let old = try GraphAnswer.parse(Self.data(Self.network))
    #expect(old.edges[0].strong)
    #expect(GraphEvidence(kind: "dm").strong && GraphEvidence(kind: "attended").strong && !GraphEvidence(kind: "meeting").strong)
  }

  @Test func readsContextsAndStorylines() throws {
    let a = try GraphAnswer.parse(Self.data("""
    {"view":"network","layout":"contexts","title":"Your circles","nodes":[
      {"id":"p_a","kind":"person","label":"A","group":0,"flags":["bridge"],"meta":{"circle":0,"circles":[0,1]},
       "evidence":[{"kind":"group","strength":"strong","title":"Climbing","members":5}]}],
     "edges":[],"groups":[{"id":0,"circle":0,"label":"Climbing","color":0,"kind":"group","link":"tg://x",
                           "evidence":[{"kind":"group","strength":"strong","title":"Climbing","members":5}]}],
     "threads":[{"id":"th:1","title":"Thread 1","topics":["topic"],"people":[{"id":"p_c","name":"Ravi","count":2}],
                 "meetings":[{"id":"m:2","title":"B","date":"2026-11-05","recordingId":"r2"},{"id":"m:1","title":"A","date":"2026-11-01","time":"10:00"}]}],
     "loose":[{"id":"m:3","title":"Dentist","date":"2026-11-06"}]}
    """))
    #expect(a.contexts && a.groups[0].kind == "group" && a.groups[0].link == "tg://x" && a.groups[0].evidence.count == 1)
    #expect(a.nodes[0].meta.circles == [0, 1] && a.nodes[0].evidence.first?.members == 5)
    let t = try #require(a.threads.first)
    #expect(t.meetings.map(\.id) == ["m:1", "m:2"] && t.first == "2026-11-01" && t.last == "2026-11-05")
    #expect(t.meetings[1].link == "suslik://meeting/r2" && t.people[0].link == "suslik://person/p_c")
    #expect(a.loose.map(\.title) == ["Dentist"] && a.loose[0].link == nil)
  }

  /// Circles: everyone in only one sits inside it; someone in two sits outside both, between them; an organisation
  /// never makes a bridge; every circle has a region.
  @Test func contextsPutPeopleInTheirCirclesAndBridgesBetween() async throws {
    // An answer from before the ranks (2026-11-19 morning): the contexts layout.
    var a = try await DemoBackend(wordDelay: 0).graph(.network())
    a.nodes = a.nodes.map { var n = $0; n.rank = nil; return n }
    #expect(a.contexts && !a.ranked)
    let l = GraphLayout.make(a)
    #expect(l.discs.count == a.groups.count)
    for n in a.nodes {
      guard let p = l.points[n.id] else { Issue.record("\(n.id) has no place"); continue }
      let inside = l.discs.filter { hypot($0.value.centre.x - p.x, $0.value.centre.y - p.y) < $0.value.radius }.map(\.key)
      if n.meta.circles.count == 1 {
        #expect(inside == [n.meta.circles[0]], "\(n.id) in \(inside), its circle \(n.meta.circles)")
      } else {
        #expect(inside.isEmpty, "the bridge \(n.id) sits inside \(inside)")
        // Nearer its own circles than any other.
        let d = l.discs.mapValues { hypot($0.centre.x - p.x, $0.centre.y - p.y) - $0.radius }
        let mine = n.meta.circles.compactMap { d[$0] }.min() ?? 0
        let others = d.filter { !n.meta.circles.contains($0.key) }.map(\.value).min() ?? .infinity
        #expect(mine <= others + 1, "\(n.id): \(mine) from its circles, \(others) from another")
      }
    }
  }

  @Test func timelineKeepsMeetingsApartAndInside() {
    let ms = (0..<12).map { i in GraphThread.Meeting(id: "m\(i)", title: "M\(i)", date: i < 8 ? "2026-11-10" : "2026-11-1\(i - 7)") }
    for width in [120.0, 400.0, 900.0] as [CGFloat] {
      let xs = GraphTimeline.positions(ms, start: "2026-09-20", end: "2026-11-19", width: width, spacing: 13)
      #expect(xs.count == 12)
      #expect(xs.values.allSatisfy { $0 >= -0.01 && $0 <= width + 0.01 }, "\(width): \(xs.values.sorted())")
      let sorted = xs.values.sorted()
      if width >= 13 * 12 { #expect(zip(sorted, sorted.dropFirst()).allSatisfy { $1 - $0 >= 12.99 }, "\(width)") }
      let labels = GraphTimeline.labels(ms.map { ($0.id, xs[$0.id]!, 40) }, in: width, first: ["m11"])
      let rects = Array(labels.values)
      for (i, r) in rects.enumerated() {
        #expect(r.minX >= 0 && r.maxX <= width)
        for q in rects[(i + 1)...] { #expect(!r.intersects(q)) }
      }
      #expect(labels["m11"] != nil, "the newest is always labelled at \(width)")
    }
    #expect(GraphTimeline.x("2026-10-20", start: "2026-09-20", end: "2026-11-19", width: 600) == 300)
    #expect(GraphTimeline.months(start: "2026-09-20", end: "2026-11-19") == ["2026-10-01", "2026-11-01"])
  }

  /// Every source the bot has, in the graph or not; the catalog's own warning line is not shown twice.
  @Test func readsTheHealthCatalog() throws {
    let h = try GraphHealth.parse(Self.data("""
    {"view":"health","totals":{},"sources":[{"id":"whatsapp","label":"WhatsApp chats","episodes":0,"status":"stale","inGraph":false,"oldest":""}],
     "catalog":[{"id":"whatsapp","label":"WhatsApp","inGraph":false,"graphSources":["whatsapp","wagroups"],"episodes":0,"newest":"","status":"stale",
                 "note":"Not in the graph yet.","export":{"where":"vault/WhatsApp","lastWrite":"2026-11-16T12:00:00Z"}},
                {"id":"garmin","label":"Garmin","inGraph":false,"graphSources":[],"status":"outside","export":null}],
     "warnings":[{"level":"warn","source":"whatsapp","text":"WhatsApp: not in the graph yet"},{"level":"warn","source":"catalog","text":"Not in the graph: Garmin."}]}
    """))
    #expect(h.catalog.map(\.id) == ["whatsapp", "garmin"] && h.catalog[0].exportLastWrite == "2026-11-16T12:00:00Z" && h.catalog[0].newest == nil)
    #expect(h.catalog[1].status == "outside" && h.catalog[1].exportWhere == nil)
    #expect(h.sources[0].inGraph == false && h.sources[0].oldest == nil)
    // WhatsApp's warning is its card's "Not in the graph yet": not a banner too.
    #expect(h.shownWarnings.isEmpty)
  }

  /// A banner says only what no card says: a source's warning is its card's state (feature: memory.page).
  @Test func bannersSayOnlyWhatNoCardSays() {
    func w(_ source: String?, _ level: String = "warn") -> GraphHealth.Warning { .init(level: level, source: source, text: "\(source ?? "-") \(level)") }
    let h = GraphHealth(totals: [:], sources: [.init(id: "telegram", label: "Telegram chats", status: "stale"), .init(id: "email", label: "Email")],
                        warnings: [w("telegram"), w("groups"), w(nil), w("email", "info"), w("catalog")],
                        catalog: [.init(id: "telegram", label: "Telegram", inGraph: true)])
    #expect(h.shownWarnings.map(\.text) == ["groups warn", "- warn"])
  }

  /// The demo's Telegram backup: "off" with no warning or issue while its history is not imported (jagajaga/suslik
  /// #29); behind once it imports, said once (its cards, no banner), and both its backups counted in the badge.
  @Test func theDemoSaysEachStaleSourceOnce() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let off = try await demo.graphHealth()
    #expect(off.sources.filter(\.isOff).map(\.id) == ["telegram", "groups"] && off.shownWarnings.isEmpty && off.warnings.filter { $0.level == "warn" }.isEmpty)
    #expect(try await demo.graphIssues().items.filter { $0.kind == "stale_source" }.isEmpty)
    await demo.showConnectHistory("telegram", "importing")
    let h = try await demo.graphHealth()
    #expect(h.shownWarnings.isEmpty)
    #expect(h.sources.filter(\.isStale).map(\.id) == ["telegram", "groups"])
    #expect(MemoryOverview(memoryImport: nil, connections: try await demo.connections(), health: h).badge == 2)
  }
}
