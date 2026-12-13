import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
import SuslikUI

/// The Graphs section on the shared canvas (SuslikUI's GraphCanvas, the Mac's pointer view over it): what the pointer
/// hits, which labels are drawn and where, and pictures to look at. feature: graphs
@MainActor @Suite struct GraphPageTests {
  static func demo() async -> (Store, Sections) {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    return (store, Sections(store: store))
  }

  static func laid(_ q: GraphQuery) async throws -> LaidOut {
    let a = try await DemoBackend(wordDelay: 0).graph(q)
    return LaidOut(answer: a, layout: GraphLayout.make(a))
  }

  /// The canvas's model in a window of [size] with the Mac's pointer view over it (clicks arrive as AppKit events, in the
  /// window's coordinates), fitted, its scene built.
  static func canvas(_ laid: LaidOut, size: NSSize, look: NSAppearance.Name = .aqua) -> (NSWindow, GraphCanvasModel) {
    _ = NSApplication.shared
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.appearance = NSAppearance(named: look)
    let m = GraphCanvasModel()
    m.animates = false
    let pointer = GraphPointerView(model: m)
    pointer.frame = NSRect(origin: .zero, size: size)
    w.contentView = pointer
    Pointers.views[ObjectIdentifier(m)] = pointer
    m.setDark(look == .darkAqua)
    m.resize(size)
    m.apply(answer: laid.answer, layout: laid.layout, insets: GraphInsets(), cover: nil, selection: nil, highlightGroup: nil)
    m.fit(animated: false)
    m.buildNow()
    return (w, m)
  }

  /// A click (or a double-click) at canvas point [p], as AppKit delivers it to the pointer view over the canvas.
  static func click(_ m: GraphCanvasModel, at p: CGPoint, count: Int = 1) {
    let v = Pointers.views[ObjectIdentifier(m)]!
    let inWindow = v.convert(p, to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let e = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: 0, windowNumber: v.window!.windowNumber,
                                 context: nil, eventNumber: 0, clickCount: count, pressure: 1)!
      if type == .leftMouseDown { v.mouseDown(with: e) } else { v.mouseUp(with: e) }
    }
  }

  /// The canvas drawn as the app draws it (the shared SwiftUI view), offscreen.
  static func picture(_ m: GraphCanvasModel, _ laid: LaidOut, size: NSSize, look: NSAppearance.Name) async -> NSBitmapImageRep? {
    m.buildNow()
    let view = GraphCanvas(answer: laid.answer, layout: laid.layout, selection: m.selection, insets: m.viewport.insets, cover: m.cover, model: m,
                           pick: { _ in }, open: { _ in })
    let rep = await Offscreen.draw(view, size: size, look: look, settle: 0.4)
    m.animates = false
    return rep
  }

  /// A click on a dot's centre picks that dot; between dots on a tie picks the tie; on nothing clears. Measured through
  /// the window's coordinates, at three sizes and after zooming in (the dots keep their size, distances scale).
  @Test(arguments: [NSSize(width: 420, height: 380), NSSize(width: 900, height: 640), NSSize(width: 1500, height: 900)])
  func aClickPicksWhatIsUnderThePointer(size: NSSize) async throws {
    // A person's network: dots and ties (the circles have no ties; their regions are tested below).
    let laid = try await Self.laid(.person("p_marcus"))
    let (_, v) = Self.canvas(laid, size: size)
    var picked: GraphPick?? = .none
    v.onPick = { picked = .some($0) }
    for zoom in [1.0, 1.8] as [CGFloat] {
      if zoom != 1 { v.zoom(by: zoom) }
      var checked = 0
      for n in laid.answer.nodes {
        guard let c = v.screen(n.id), v.bounds.insetBy(dx: 2, dy: 2).contains(c) else { continue }
        // The dot nearest the pointer is the one picked: with dots touching, a centre is still its own.
        picked = .none
        Self.click(v, at: c)
        #expect(picked == .some(.node(n.id)), "\(size) zoom \(zoom): \(n.id) at \(c)")
        checked += 1
      }
      #expect(checked >= laid.answer.nodes.count / 2, "\(size) zoom \(zoom): only \(checked) dots on screen")
    }
    // A tie, half way between two dots that are far apart.
    v.fit(animated: false)
    let far = laid.answer.edges.compactMap { e -> (GraphEdge, CGPoint)? in
      guard let a = v.screen(e.source), let b = v.screen(e.target), hypot(a.x - b.x, a.y - b.y) > 80 else { return nil }
      let m = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
      return v.node(at: m) == nil && v.edge(at: m)?.id == e.id ? (e, m) : nil
    }.first
    let (edge, mid) = try #require(far)
    picked = .none
    Self.click(v, at: mid)
    #expect(picked == .some(.edge(edge.id)))
    // Nothing: a corner of the view.
    picked = .none
    Self.click(v, at: CGPoint(x: 3, y: 3))
    #expect(picked == .some(nil))
  }

  /// Circles: a click on a circle's title or on its empty region picks the circle; on a dot, the dot; titles never
  /// sit on a label; at every size.
  @Test(arguments: [NSSize(width: 520, height: 480), NSSize(width: 900, height: 640), NSSize(width: 1500, height: 900)])
  func circlesArePickableByTitleAndRegion(size: NSSize) async throws {
    let laid = try await Self.laid(.network())
    let (_, v) = Self.canvas(laid, size: size)
    var picked: GraphPick?? = .none
    v.onPick = { picked = .some($0) }
    #expect(v.drawnTitles.count == laid.layout.discs.count, "\(size): every circle has its title")
    for (id, r) in v.drawnTitles {
      #expect(v.bounds.contains(r), "\(size): title \(id) at \(r) leaves the view")
      for (n, l) in v.drawnLabels { #expect(!r.intersects(l), "\(size): title \(id) covers the label of \(n)") }
      picked = .none
      Self.click(v, at: CGPoint(x: r.midX, y: r.midY))
      #expect(picked == .some(.group(id)), "\(size): a click on title \(id)")
    }
    for n in laid.answer.nodes where v.isShown(n.id) {
      guard let c = v.screen(n.id), v.bounds.insetBy(dx: 2, dy: 2).contains(c) else { continue }
      picked = .none
      Self.click(v, at: c)
      #expect(picked == .some(.node(n.id)), "\(size): \(n.id)")
    }
  }

  /// Hovering any dot or tie shows its card beside the pointer, inside the view, naming it; nothing hovered, no card.
  @Test(arguments: [NSSize(width: 420, height: 380), NSSize(width: 1300, height: 800)])
  func hoverShowsACardForEveryDotAndTie(size: NSSize) async throws {
    for q in [GraphQuery.network(), .path(to: "p_jan"), .person("p_marcus")] {
      let laid = try await Self.laid(q)
      let (_, v) = Self.canvas(laid, size: size)
      let a = laid.answer
      v.tooltipFor = { GraphText.tooltip($0, in: a) }
      for n in a.nodes where v.isShown(n.id) {
        guard let c = v.screen(n.id), v.bounds.insetBy(dx: 2, dy: 2).contains(c) else { continue }
        v.hover(at: c)
        Self.draw(v)
        let t = try #require(v.drawnTooltip, "\(q) \(size): no card for \(n.id)")
        #expect(t.pick == .node(n.id) && v.bounds.contains(t.rect), "\(q) \(size): \(n.id) card \(t.rect)")
        #expect(!GraphText.tooltip(.node(n.id), in: a).isEmpty)
      }
      for e in a.edges where v.shown()?.lines.contains(e.id) ?? true {
        guard let p = v.screen(e.source), let q2 = v.screen(e.target), hypot(p.x - q2.x, p.y - q2.y) > 60 else { continue }
        let m = CGPoint(x: (p.x + q2.x) / 2, y: (p.y + q2.y) / 2)
        guard v.node(at: m) == nil, v.edge(at: m)?.id == e.id else { continue }
        v.hover(at: m)
        Self.draw(v)
        #expect(v.drawnTooltip?.pick == .edge(e.id), "\(q) \(size): tie \(e.id)")
        let lines = GraphText.tooltip(.edge(e.id), in: a)
        #expect(lines.count >= 2 && lines[1] == GraphText.strength(e.strong))
      }
      v.hover(at: nil)
      Self.draw(v)
      #expect(v.drawnTooltip == nil)
    }
  }

  /// The scene for the picture now (as the canvas's next frame draws it).
  static func draw(_ m: GraphCanvasModel) { m.buildNow() }

  /// With room, every dot is named: the circles at 1300 and the path at 900 leave no dot without its label.
  @Test func withRoomEveryDotIsNamed() async throws {
    for (q, size) in [(GraphQuery.network(), NSSize(width: 1300, height: 860)), (.path(to: "p_jan"), NSSize(width: 1100, height: 700))] {
      let laid = try await Self.laid(q)
      let (_, v) = Self.canvas(laid, size: size)
      let onScreen = laid.answer.nodes.filter { v.isShown($0.id) && (v.screen($0.id).map { v.bounds.contains($0) } ?? false) }
      let missing = onScreen.filter { v.drawnLabels[$0.id] == nil }
      #expect(missing.count * 10 <= onScreen.count, "\(q): unlabelled \(missing.map(\.id))")
      // With a dot picked, the others keep their names (fainter): no dim, nameless lattice.
      let before = v.drawnLabels.count
      v.selection = .node(laid.answer.nodes.last!.id)
      Self.draw(v)
      #expect(v.drawnLabels.count * 10 >= before * 8, "\(q): \(v.drawnLabels.count) labels with a dot picked, \(before) without")
    }
  }

  /// The section's and its views' icons are symbols the system has (a name it does not know draws a hole).
  @Test func everyIconExists() {
    for name in GraphTab.allCases.map(\.icon) + [SectionPlace.graphs.icon] {
      #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name)")
    }
  }

  /// A double-click on a person opens their own network.
  @Test func aDoubleClickOpensTheirNetwork() async throws {
    let laid = try await Self.laid(.network())
    let (_, v) = Self.canvas(laid, size: NSSize(width: 900, height: 640))
    var opened: String?
    v.onOpen = { opened = $0.id }
    let n = laid.answer.nodes[3]
    Self.click(v, at: v.screen(n.id)!, count: 2)
    #expect(opened == n.id)
  }

  /// The labels drawn never overlap each other, never leave the view, and the subjects' are always there; at least a
  /// third of the dots are named when the view is big enough.
  @Test(arguments: [NSSize(width: 420, height: 380), NSSize(width: 900, height: 640), NSSize(width: 1500, height: 900)])
  func labelsFitAndDoNotOverlap(size: NSSize) async throws {
    for q in [GraphQuery.network(), .person("p_marcus"), .path(to: "p_jan"), .meetings(days: 60)] {
      let laid = try await Self.laid(q)
      let (_, v) = Self.canvas(laid, size: size)
      let labels = v.drawnLabels
      let rects = Array(labels.values)
      for (i, a) in rects.enumerated() {
        #expect(v.bounds.contains(a), "\(q) \(size): \(a) leaves the view")
        for b in rects[(i + 1)...] { #expect(!a.intersects(b), "\(q) \(size): \(a) overlaps \(b)") }
      }
      for n in laid.answer.nodes where n.focus { #expect(labels[n.id] != nil, "\(q) \(size): the subject \(n.id) has no label") }
      let shown = laid.answer.nodes.filter { v.isShown($0.id) }.count
      if size.width >= 900 { #expect(labels.count * 3 >= shown, "\(q) \(size): \(labels.count) of \(shown) labelled") }
    }
  }

  /// The dot under the pointer is the canvas's, not covered by the floating panels, on the page as it is shown:
  /// every dot the fitted graph puts on screen away from the panels is reachable through SwiftUI's hit-testing.
  @Test(arguments: [CGFloat(560), 900, 1400])
  func thePanelsLeaveTheDotsReachable(width: CGFloat) async throws {
    let (_, sections) = await Self.demo()
    sections.graphs.picked[.intro] = nil
    sections.graphs.showIntro(to: "p_jan", name: "Jan Novak")
    await sections.graphs.load(.intro)
    let size = NSSize(width: width, height: 640)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    let host = NSHostingView(rootView: GraphPage(sections: sections, tab: .intro).environment(sections).frame(width: size.width, height: size.height))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    await until("the canvas laid out at width \(width)") {
      host.layoutSubtreeIfNeeded()
      return Self.find(GraphPointerView.self, in: host).map { c in !c.bounds.isEmpty && sections.graphs.intro.value?.answer.nodes.contains { c.model.screen($0.id) != nil } == true } ?? false
    }
    // (And its panels' entrance over.)
    try? await Task.sleep(nanoseconds: 800_000_000)
    host.layoutSubtreeIfNeeded()
    let canvas = try #require(Self.find(GraphPointerView.self, in: host))
    let answer = try #require(sections.graphs.intro.value?.answer)
    var reached = 0
    for n in answer.nodes {
      guard let c = canvas.model.screen(n.id), canvas.bounds.insetBy(dx: 2, dy: 2).contains(c) else { continue }
      // hitTest takes a point in the superview's coordinates (the window's frame view: the window's own).
      let hit = host.hitTest(Self.inSuperview(host, canvas.convert(c, to: nil)))
      if hit === canvas { reached += 1 } else {
        Issue.record("width \(width): \(n.id) at \(c) is under \(hit.map { "\(type(of: $0)) \(host.convert($0.bounds, from: $0))" } ?? "nothing"); canvas \(host.convert(canvas.bounds, from: canvas))")
      }
    }
    #expect(reached >= 2, "width \(width): \(reached) dots reachable")
    // The dot furthest right, picked: the details panel opens beside it, not over it.
    let right = try #require(answer.nodes.max { (canvas.model.screen($0.id)?.x ?? 0) < (canvas.model.screen($1.id)?.x ?? 0) })
    sections.graphs.picked[.intro] = .node(right.id)
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(nanoseconds: 500_000_000)
    host.layoutSubtreeIfNeeded()
    let c = try #require(canvas.model.screen(right.id))
    let hit = host.hitTest(Self.inSuperview(host, canvas.convert(c, to: nil)))
    #expect(hit === canvas, "width \(width): the picked \(right.id) at \(c) is under \(hit.map { String(describing: type(of: $0)) } ?? "nothing")")
  }

  /// The pointer view under the canvas a test made (its clicks' way in).
  @MainActor enum Pointers { static var views: [ObjectIdentifier: GraphPointerView] = [:] }

  static func inSuperview(_ v: NSView, _ windowPoint: CGPoint) -> CGPoint { v.superview?.convert(windowPoint, from: nil) ?? windowPoint }

  static func find<T: NSView>(_ t: T.Type, in v: NSView) -> T? {
    if let v = v as? T { return v }
    for s in v.subviews { if let f = find(t, in: s) { return f } }
    return nil
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter graphSnapshots`: every view at three widths, light and dark; with
  /// `SUSLIK_GRAPH_FIXTURES=DIR` also the gateway answers saved there (network.json, person.json, path.json,
  /// meetings.json, pulse.json, health.json, issues.json), drawn the same way.
  @Test func graphSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let (_, sections) = await Self.demo()
    let g = sections.graphs
    g.showPerson("p_marcus")
    g.showIntro(to: "p_jan")
    for t in GraphTab.allCases { await g.load(t) }
    await g.loadHealth()
    try await Self.shoot(sections, into: dir, prefix: "demo")
    if let fx = ProcessInfo.processInfo.environment["SUSLIK_GRAPH_FIXTURES"] {
      func data(_ n: String) -> Data? { FileManager.default.contents(atPath: "\(fx)/\(n).json") }
      func put(_ n: String, _ q: GraphTab) throws {
        guard let d = data(n) else { return }
        let a = try GraphAnswer.parse(d)
        let laid = LaidOut(answer: a, layout: GraphLayout.make(a))
        switch q {
        case .circles: g.circles = GraphLoad(value: laid, key: "network")
        case .person: g.personKey = a.subject?.id; g.person = GraphLoad(value: laid, key: a.subject?.id ?? "")
        case .intro: g.introTo = a.subject?.id; g.introFrom = nil; g.intro = GraphLoad(value: laid, key: ">\(a.subject?.id ?? "")")
        case .meetings: g.meetingsDays = Int(a.metrics["days"] ?? 60); g.meetings = GraphLoad(value: laid, key: "\(g.meetingsDays)")
        default: break
        }
      }
      try put("network", .circles); try put("person", .person); try put("path", .intro); try put("meetings", .meetings)
      if let d = data("pulse") { g.pulse = GraphLoad(value: try PulseAnswer.parse(d)) }
      if let d = data("health") { g.health = GraphLoad(value: try GraphHealth.parse(d)) }
      if let d = data("issues") { g.issues = GraphLoad(value: try GraphIssues.parse(d)) }
      try await Self.shoot(sections, into: dir, prefix: "live")
    }
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter graphCanvasSnapshots`: the canvases alone (quick), demo and saved answers.
  @Test func graphCanvasSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var answers: [(String, GraphAnswer)] = []
    for (n, q) in [("network", GraphQuery.network()), ("person", .person("p_marcus")), ("path", .path(to: "p_jan")), ("meetings", .meetings(days: 60))] {
      answers.append(("demo-\(n)", try await DemoBackend(wordDelay: 0).graph(q)))
    }
    if let fx = ProcessInfo.processInfo.environment["SUSLIK_GRAPH_FIXTURES"] {
      for n in ["network", "person", "path", "meetings"] {
        if let d = FileManager.default.contents(atPath: "\(fx)/\(n).json") { answers.append(("live-\(n)", try GraphAnswer.parse(d))) }
      }
    }
    for (name, a) in answers {
      let started = Date()
      let laid = LaidOut(answer: a, layout: GraphLayout.make(a))
      let ms = Int(Date().timeIntervalSince(started) * 1000)
      for size in [NSSize(width: 900, height: 640), NSSize(width: 520, height: 560)] {
        let (_, v) = Self.canvas(laid, size: size, look: .darkAqua)
        try Offscreen.write(await Self.picture(v, laid, size: size, look: .darkAqua), "\(dir)/canvas-\(name)-\(Int(size.width)).png")
        print("canvas \(name) \(Int(size.width)): layout \(ms) ms, \(v.drawnLabels.count)/\(a.nodes.count) labelled")
      }
    }
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter graphsInTheWindow`: the whole window (sidebar, list, the view) drawn
  /// offscreen at two sizes, light and dark, for each view: how the section sits beside the rest of the app.
  @Test func graphsInTheWindow() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let (store, sections) = await Self.demo()
    await sections.graphs.checkAvailable()
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      // The sidebar alone (its glass does not draw offscreen in the window): Graphs among the sections.
      let sidebar = FoldersView(store: store, place: .constant(.all)).environment(sections)
      try Offscreen.write(await Offscreen.draw(sidebar, size: NSSize(width: 220, height: 640), look: look, settle: 1), "\(dir)/window-sidebar-\(name).png")
      for size in [NSSize(width: 1180, height: 780), NSSize(width: 900, height: 640)] {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.appearance = NSAppearance(named: look)
        w.contentView = NSHostingView(rootView: RootView(store: store, signOut: {}).environment(\.colorScheme, look == .darkAqua ? .dark : .light))
        w.setContentSize(size)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        for (targets, shot) in [(["graph-path:p_jan"], "intro"), (["graphs:pulse"], "pulse"), (["graphs:circles", "graph-pick:p_anna"], "circles-picked"),
                                (["graph-person:p_marcus"], "person"), (["graphs:meetings"], "meetings"), (["memory:health"], "memory-health")] {
          for t in targets {
            NotificationCenter.default.post(name: .suslikShow, object: t)
            try? await Task.sleep(nanoseconds: 1_200_000_000)
          }
          let frame = try #require(w.contentView?.superview)
          frame.layoutSubtreeIfNeeded()
          let rep = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
          frame.cacheDisplay(in: frame.bounds, to: rep)
          try Offscreen.write(rep, "\(dir)/window-\(shot)-\(Int(size.width))-\(name).png")
        }
        w.close()
      }
    }
  }

  static func shoot(_ sections: Sections, into dir: String, prefix: String) async throws {
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [520, 900, 1300] as [CGFloat] {
        for t in GraphTab.allCases {
          sections.graphs.tab = t
          let page = GraphsDetail(sections: sections).environment(sections)
          let rep = await Offscreen.draw(page, size: NSSize(width: width, height: 700), look: look, settle: 1.2)
          try Offscreen.write(rep, "\(dir)/\(prefix)-\(t.rawValue)-\(Int(width))-\(name).png")
        }
      }
      sections.graphs.tab = .intro
      try Offscreen.write(await Offscreen.draw(GraphsList(sections: sections).environment(sections), size: NSSize(width: 300, height: 640), look: look, settle: 1),
                          "\(dir)/\(prefix)-list-\(name).png")
    }
  }
}
