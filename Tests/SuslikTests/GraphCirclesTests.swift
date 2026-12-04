import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
import SuslikUI

/// The circles drawn offscreen with semantic zoom (AppKit's own drawing, measured through the window's coordinates):
/// who is on screen at which zoom, what a click hits, what a circle's focus shows, which names are drawn, and pictures
/// of the demo's and the live answer at three widths, light and dark, three zooms.
/// feature: graphs.circles.zoom, graphs.circles.lines, graphs.circles.names
@MainActor @Suite struct GraphCirclesTests {
  nonisolated static let sizes = [NSSize(width: 520, height: 560), NSSize(width: 900, height: 640), NSSize(width: 1300, height: 820)]

  static func laid() async throws -> LaidOut {
    let a = try await DemoBackend(wordDelay: 0).graph(.network(limit: GraphQuery.networkLimit))
    return LaidOut(answer: a, layout: GraphLayout.make(a))
  }

  static func canvas(_ laid: LaidOut, size: NSSize, look: NSAppearance.Name = .aqua) -> (NSWindow, GraphCanvasView) {
    let (w, v) = GraphPageTests.canvas(laid, size: size, look: look)
    v.animateFocus = false
    v.tooltipFor = { GraphText.tooltip($0, in: laid.answer) }
    return (w, v)
  }

  /// A point inside the view where nothing is drawn: no dot, no line, no title, no label, no region.
  static func empty(_ v: GraphCanvasView) -> CGPoint? {
    for y in stride(from: 6, to: v.bounds.height - 6, by: 7) {
      for x in stride(from: 6, to: v.bounds.width - 6, by: 7) {
        let p = CGPoint(x: x, y: y)
        if v.pick(at: p) == nil, !v.drawnLabels.values.contains(where: { $0.insetBy(dx: -4, dy: -4).contains(p) }) { return p }
      }
    }
    return nil
  }

  /// At the fitted zoom about 30 people show (fewer in a small window), each circle's leads among them; zooming in
  /// shows more by rank, never fewer, and nobody moves; zooming out hides them again.
  @Test(arguments: sizes)
  func zoomingInShowsMorePeopleWhereTheyWere(size: NSSize) async throws {
    let laid = try await Self.laid()
    let (_, v) = Self.canvas(laid, size: size)
    let a = laid.answer
    let fitted = try #require(v.shown()).visible
    let base = GraphReveal.baseCount(CGSize(width: size.width - 32, height: size.height - 32))
    #expect(fitted.count == Set(a.revealOrder.prefix(base)).union(a.nodes.filter(\.meta.lead).map(\.id)).count, "\(size): \(fitted.count) shown fitted")
    #expect(size.width < 800 || (28...32).contains(fitted.count), "\(size): about 30 at the fitted size, got \(fitted.count)")
    for n in a.nodes where n.meta.lead { #expect(fitted.contains(n.id), "\(size): lead \(n.id)") }
    let before = Dictionary(uniqueKeysWithValues: a.nodes.map { ($0.id, v.screen($0.id)!) })
    var last = fitted
    for level in [1.5, 2.2, 3, 4] as [CGFloat] {
      v.zoom(toLevel: level)
      GraphPageTests.draw(v)
      let now = try #require(v.shown()).visible
      #expect(now.isSuperset(of: last) && now.count > last.count || now.count == a.nodes.count, "\(size) zoom \(level): \(now.count) after \(last.count)")
      // Nobody moved: every dot is where the same zoom of the fitted picture puts it.
      let k = v.scale / v.fitScale
      let origin = try #require(v.screen(a.nodes[0].id)), was = before[a.nodes[0].id]!
      for n in a.nodes.prefix(60) {
        let p = v.screen(n.id)!, b = before[n.id]!
        #expect(abs((p.x - origin.x) - (b.x - was.x) * k) < 0.01 && abs((p.y - origin.y) - (b.y - was.y) * k) < 0.01, "\(n.id) moved")
      }
      last = now
    }
    v.fit(animated: false)
    GraphPageTests.draw(v)
    #expect(v.shown()?.visible == fitted, "\(size): zoomed back out, the same few")
    #expect(v.zoomLevel == 1)
  }

  /// A click picks the dot under it (only dots on screen: a person not yet revealed is not there to hit), the line under
  /// it (only lines drawn), a circle's region where nothing else is, and empty space clears; at three widths and two
  /// zooms.
  @Test(arguments: sizes)
  func aClickHitsWhatIsDrawn(size: NSSize) async throws {
    let laid = try await Self.laid()
    let (_, v) = Self.canvas(laid, size: size)
    let a = laid.answer
    var picked: GraphPick?? = .none
    v.onPick = { picked = .some($0) }
    for level in [1.0, 2.2] as [CGFloat] {
      v.fit(animated: false)
      if level > 1 { v.zoom(toLevel: level) }
      GraphPageTests.draw(v)
      let (vis, lines) = try #require(v.shown())
      var dots = 0, hidden = 0, ties = 0, unseen = 0
      for n in a.nodes {
        guard let c = v.screen(n.id), v.bounds.insetBy(dx: 3, dy: 3).contains(c) else { continue }
        picked = .none
        GraphPageTests.click(v, at: c)
        if vis.contains(n.id) {
          #expect(picked == .some(.node(n.id)), "\(size) zoom \(level): \(n.id) at \(c) picked \(String(describing: picked))")
          dots += 1
        } else {
          #expect(picked != .some(.node(n.id)), "\(size) zoom \(level): the hidden \(n.id) was hit")
          hidden += 1
        }
      }
      #expect(dots >= 10, "\(size) zoom \(level): \(dots) dots on screen")
      #expect(level > 1 || hidden > 0, "\(size): someone is still to reveal")
      for e in a.edges where vis.contains(e.source) && vis.contains(e.target) {
        guard let p = v.screen(e.source), let q = v.screen(e.target), hypot(p.x - q.x, p.y - q.y) > 70 else { continue }
        let m = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
        guard v.bounds.insetBy(dx: 4, dy: 4).contains(m), v.node(at: m) == nil else { continue }
        if lines.contains(e.id) {
          guard v.edge(at: m)?.id == e.id else { continue }
          picked = .none
          GraphPageTests.click(v, at: m)
          #expect(picked == .some(.edge(e.id)), "\(size) zoom \(level): line \(e.id)")
          ties += 1
        } else {
          // A pruned line is not drawn: nothing of it to hit.
          #expect(v.edge(at: m)?.id != e.id, "\(size) zoom \(level): the pruned \(e.id) was hit")
          unseen += 1
        }
      }
      #expect(ties >= 2, "\(size) zoom \(level): \(ties) lines clicked")
      // A region where no dot, line or title is.
      var regions = 0
      for (id, d) in laid.layout.discs.sorted(by: { $0.key < $1.key }) {
        let c = v.screen(d.centre), r = d.radius * v.scale
        let spot = stride(from: 0.2, through: 0.85, by: 0.13).flatMap { f in stride(from: 0.0, to: 6.28, by: 0.4).map { t in
          CGPoint(x: c.x + cos(t) * r * f, y: c.y + sin(t) * r * f) } }
          .first { v.bounds.insetBy(dx: 4, dy: 4).contains($0) && v.node(at: $0) == nil && v.edge(at: $0) == nil && v.group(at: $0) == id }
        guard let spot else { continue }
        picked = .none
        GraphPageTests.click(v, at: spot)
        #expect(picked == .some(.group(id)), "\(size) zoom \(level): region \(id) at \(spot)")
        regions += 1
      }
      #expect(regions >= 3, "\(size) zoom \(level): \(regions) regions clicked")
      if let p = Self.empty(v) {
        picked = .none
        GraphPageTests.click(v, at: p)
        #expect(picked == .some(nil), "\(size) zoom \(level): empty space at \(p)")
      } else if level == 1 {
        Issue.record("\(size): no empty space at all")
      }
    }
  }

  /// A circle picked: the view zooms to its people, all of them on screen and most of them named, the others dim; a
  /// person of it picked keeps the circle; cleared: back to the whole picture.
  @Test(arguments: sizes)
  func aCircleZoomsToItsPeople(size: NSSize) async throws {
    let laid = try await Self.laid()
    let (_, v) = Self.canvas(laid, size: size)
    let a = laid.answer
    let g = try #require(a.groups.max { a.members(of: $0.circleId).count < a.members(of: $1.circleId).count })
    // The details panel: beside the graph in a wide window, along its bottom in a narrow one (as GraphPage puts it).
    let wide = size.width >= 640
    v.cover = wide ? .trailing(324) : .bottom(274)
    v.selection = .group(g.circleId)
    GraphPageTests.draw(v)
    #expect(v.focusedGroup == g.circleId && v.zoomLevel > 1, "\(size): zoomed to \(v.zoomLevel)")
    let vis = try #require(v.shown()).visible
    let members = a.members(of: g.circleId)
    #expect(Set(members).isSubset(of: vis), "\(size): every member of \(g.label) is shown")
    let own = a.ownMembers(of: g.circleId)
    let onScreen = own.filter { v.screen($0).map { v.bounds.contains($0) && (wide ? $0.x < v.bounds.width - 324 : $0.y < v.bounds.height - 274) } ?? false }
    #expect(onScreen.count == own.count, "\(size): \(own.count - onScreen.count) of its own people off screen or under the panel")
    let named = own.filter { v.drawnLabels[$0] != nil }
    print("focus \(size): \(named.count) of \(own.count) named, zoom \(v.zoomLevel)")
    #expect(named.count * 10 >= own.count * (size.width < 800 ? 3 : 7), "\(size): \(named.count) of \(own.count) named")
    // No name under the details panel.
    let panel = wide ? CGRect(x: v.bounds.width - 324, y: 0, width: 324, height: v.bounds.height) : CGRect(x: 0, y: v.bounds.height - 274, width: v.bounds.width, height: 274)
    for (id, r) in v.drawnLabels { #expect(!r.intersects(panel), "\(size): \(id)'s name is under the panel") }
    // Renamed (the same people, a new answer): the picture he looks at stays.
    let zoom = v.zoomLevel, spot = v.screen(own[0])
    v.answer = a.renamed(GraphCircleName(key: g.key ?? "", label: "Renamed", nameSource: "owner"))
    GraphPageTests.draw(v)
    #expect(v.focusedGroup == g.circleId && v.zoomLevel == zoom && v.screen(own[0]) == spot, "\(size): a rename moved the picture")
    // One of them picked: its ties lit, the circle stays.
    let p = own[1]
    v.selection = .node(p)
    GraphPageTests.draw(v)
    #expect(v.focusedGroup == g.circleId)
    let after = try #require(v.shown())
    #expect(a.neighbours(of: p).isSubset(of: after.visible))
    #expect(a.edges(of: p).filter(\.strong).allSatisfy { after.lines.contains($0.id) }, "every line of the picked person")
    #expect(v.drawnLabels[p] != nil)
    v.selection = nil
    GraphPageTests.draw(v)
    #expect(v.focusedGroup == nil && v.zoomLevel == 1)
  }

  /// A canvas that gets its size after a circle was picked (the page rebuilds it when he comes back to Circles) frames
  /// the circle as one picked on screen does.
  @Test func aCirclePickedBeforeTheCanvasHasASizeIsFramed() async throws {
    let laid = try await Self.laid()
    let size = NSSize(width: 1300, height: 820)
    let (_, ref) = Self.canvas(laid, size: size)
    let g = try #require(laid.answer.groups.first)
    ref.cover = .trailing(324)
    ref.selection = .group(g.circleId)
    let v = GraphCanvasView(frame: .zero)
    v.animateFocus = false
    v.answer = laid.answer
    v.layout = laid.layout
    v.cover = .trailing(324)
    v.selection = .group(g.circleId)
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    w.contentView = v
    v.setFrameSize(size)
    let id = try #require(laid.answer.ownMembers(of: g.circleId).first)
    let a = try #require(v.screen(id)), b = try #require(ref.screen(id))
    #expect(abs(v.zoomLevel - ref.zoomLevel) < 0.01 && hypot(a.x - b.x, a.y - b.y) < 1, "\(a) vs \(b), zoom \(v.zoomLevel) vs \(ref.zoomLevel)")
  }

  /// A person picked from the fitted picture: their neighbours come on screen (wherever they rank) with their lines.
  @Test func aPickedPersonBringsTheirTies() async throws {
    let laid = try await Self.laid()
    let (_, v) = Self.canvas(laid, size: NSSize(width: 900, height: 640))
    let a = laid.answer
    let fitted = try #require(v.shown()).visible
    let p = try #require(a.revealOrder.first { id in fitted.contains(id) && a.neighbours(of: id).contains { !fitted.contains($0) } })
    v.selection = .node(p)
    GraphPageTests.draw(v)
    let now = try #require(v.shown())
    #expect(a.neighbours(of: p).isSubset(of: now.visible))
    #expect(a.edges(of: p).allSatisfy { now.lines.contains($0.id) })
  }

  /// Names never overlap each other, a title, or a dot on screen, never leave the view, only people on screen have
  /// them; there are more of them as he zooms in; at three widths and three zooms.
  @Test(arguments: sizes)
  func namesFitAtEveryZoom(size: NSSize) async throws {
    let laid = try await Self.laid()
    let (_, v) = Self.canvas(laid, size: size)
    let a = laid.answer
    var counts: [Int] = []
    for level in [1.0, 2.2, 4] as [CGFloat] {
      v.fit(animated: false)
      if level > 1 { v.zoom(toLevel: level) }
      GraphPageTests.draw(v)
      let vis = try #require(v.shown()).visible
      let labels = v.drawnLabels
      let rects = Array(labels)
      for (i, (id, r)) in rects.enumerated() {
        #expect(vis.contains(id), "\(size) zoom \(level): a name for the hidden \(id)")
        #expect(v.bounds.contains(r), "\(size) zoom \(level): \(id) leaves the view")
        for (other, q) in rects[(i + 1)...] { #expect(!r.intersects(q), "\(size) zoom \(level): \(id) overlaps \(other)") }
        for (t, q) in v.drawnTitles { #expect(!r.intersects(q), "\(size) zoom \(level): \(id) covers title \(t)") }
        for n in a.nodes where vis.contains(n.id) && n.id != id {
          guard let c = v.screen(n.id) else { continue }
          #expect(!GraphLabels.circle(c, v.radius(n), hits: r), "\(size) zoom \(level): \(id)'s name covers \(n.id)")
        }
      }
      counts.append(labels.count)
      let onScreen = vis.filter { v.screen($0).map { v.bounds.contains($0) } ?? false }
      if level == 1 { #expect(labels.count * 10 >= onScreen.count * (size.width < 800 ? 6 : 8), "\(size): \(labels.count) of \(onScreen.count) named fitted") }
    }
    #expect(counts[1] >= counts[0], "\(size): names \(counts)")
  }

  /// A double-click on empty space zooms in a step, another, then back to the whole picture; on a person, their network.
  @Test func aDoubleClickStepsTheZoom() async throws {
    let laid = try await Self.laid()
    let (_, v) = Self.canvas(laid, size: NSSize(width: 900, height: 640))
    let p = try #require(Self.empty(v))
    var levels: [CGFloat] = []
    for _ in 0..<3 {
      v.zoomStep(around: p)
      levels.append((v.zoomLevel * 10).rounded() / 10)
    }
    #expect(levels == [2.2, 4, 1])
    var opened: String?
    v.onOpen = { opened = $0.id }
    let n = laid.answer.revealOrder[0]
    GraphPageTests.click(v, at: v.screen(n)!, count: 2)
    #expect(opened == n)
    // Zooming out never goes below the whole picture.
    v.zoom(by: 0.2)
    #expect(v.zoomLevel == 1)
  }

  /// The rename goes through the model: shown at once, kept by the gateway, null back to the generated name; a name
  /// too long is refused with a message and nothing changes.
  @Test func renamingACircle() async throws {
    let (_, sections) = await GraphPageTests.demo()
    let g = sections.graphs
    await g.load(.circles)
    let a = try #require(g.circles.value?.answer)
    #expect(a.ranked && a.nodes.count > 120, "the circles ask for everyone: \(a.nodes.count)")
    let key = try #require(a.groups.first { $0.generatedName == "Film club crew (F-5)" }?.key)
    #expect(await g.renameCircle(key: key, name: "Film crew"))
    #expect(g.circles.value?.answer.groups.first { $0.key == key }?.label == "Film crew")
    #expect(g.circles.value?.answer.groups.first { $0.key == key }?.nameSource == "owner")
    #expect(!(await g.renameCircle(key: key, name: String(repeating: "й", count: 41))) && g.renameError != nil)
    #expect(g.circles.value?.answer.groups.first { $0.key == key }?.label == "Film crew")
    #expect(await g.renameCircle(key: key, name: nil))
    #expect(g.circles.value?.answer.groups.first { $0.key == key }.map { ($0.label, $0.nameSource) } ?? ("", nil) == ("Film club crew (F-5)", "generated"))
    // Each rename refetched the circles. The first refetch, asked while the name was "Film crew", may land after the
    // second rename (its layout started first, or waited for a busy core): it must not put "Film crew" back, not
    // even until the second refetch lands (it did, and a check 0.3 s later saw it when the Mac builder was busy).
    #expect(g.refetches.count == 2)
    let label = { g.circles.value?.answer.groups.first { $0.key == key }?.label ?? "-" }
    let landed = Landed()
    let all = g.refetches
    Task { for r in all { await r.value }; landed.all = true }
    // Looked at every 2 ms (finer than `until`'s 10 ms), however long a busy Mac takes to land them (it was 30 s).
    var shown = [label()]
    let end = ContinuousClock.now.advanced(by: waitLimit)
    while !(landed.all && !g.circles.loading), ContinuousClock.now < end {
      try? await Task.sleep(nanoseconds: 2_000_000)
      if label() != shown.last { shown.append(label()) }
    }
    if label() != shown.last { shown.append(label()) }
    #expect(landed.all && !g.circles.loading, "the refetches landed within \(waitLimit)")
    #expect(shown == ["Film club crew (F-5)"], "what the circle was called meanwhile: \(shown)")
  }

  // MARK: pictures

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter GraphCirclesTests/circlePictures`: the circles canvas at 520/900/1300,
  /// light and dark, fitted, at 2.2× and 4× (about the biggest circle), a circle focused and a person picked; with
  /// `SUSLIK_GRAPH_FIXTURES=DIR` the live answer saved there (network.json) too; and the page with its panel, and the
  /// circle's sheets.
  @Test func circlePictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    var answers = [("demo", try await Self.laid())]
    if let fx = ProcessInfo.processInfo.environment["SUSLIK_GRAPH_FIXTURES"], let d = FileManager.default.contents(atPath: "\(fx)/network.json") {
      let a = try GraphAnswer.parse(d)
      answers.append(("live", LaidOut(answer: a, layout: GraphLayout.make(a))))
    }
    for (name, laid) in answers {
      let a = laid.answer
      let big = try #require(a.groups.max { a.ownMembers(of: $0.circleId).count < a.ownMembers(of: $1.circleId).count })
      for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for size in Self.sizes {
          let (_, v) = Self.canvas(laid, size: size, look: look)
          func shoot(_ tag: String) throws {
            GraphPageTests.draw(v)
            let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
            v.cacheDisplay(in: v.bounds, to: rep)
            try Offscreen.write(rep, "\(dir)/circles-\(name)-\(tag)-\(Int(size.width))-\(lname).png")
            print("circles \(name) \(tag) \(Int(size.width)) \(lname): \(v.shown()?.visible.count ?? 0) shown, \(v.shown()?.lines.count ?? 0) lines, \(v.drawnLabels.count) named")
          }
          try shoot("z1")
          for level in [2.2, 4] as [CGFloat] {
            v.fit(animated: false)
            // About the middle of the biggest circle (where zooming in has people to show).
            if let d = laid.layout.discs[big.circleId] { v.look(at: d.centre, level: level) } else { v.zoom(toLevel: level) }
            try shoot("z\(level == 4 ? "4" : "2")")
          }
          v.fit(animated: false)
          v.selection = .group(big.circleId)
          try shoot("focus")
          v.selection = nil
          let person = a.revealOrder.first { !a.neighbours(of: $0).isEmpty } ?? a.revealOrder[0]
          v.selection = .node(person)
          try shoot("picked")
          v.selection = nil
        }
      }
      // The page: the canvas with its legend, zoom and the focused circle's panel; the circle's sheets.
      let (_, sections) = await GraphPageTests.demo()
      sections.graphs.circles = GraphLoad(value: laid, key: "network")
      sections.graphs.tab = .circles
      for (look, lname) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
        for width in [520, 900, 1300] as [CGFloat] {
          sections.graphs.picked[.circles] = .group(big.circleId)
          let page = GraphsDetail(sections: sections).environment(sections)
          try Offscreen.write(await Offscreen.draw(page, size: NSSize(width: width, height: 720), look: look, settle: 1.2),
                              "\(dir)/circles-\(name)-page-\(Int(width))-\(lname).png")
        }
        sections.graphs.picked[.circles] = nil
        let g = try #require(a.groups.first { !$0.merged.isEmpty } ?? a.groups.first)
        try Offscreen.write(await Offscreen.draw(CircleMadeOfSheet(answer: a, group: g), size: NSSize(width: 440, height: 520), look: look, settle: 0.6),
                            "\(dir)/circles-\(name)-madeof-\(lname).png")
        try Offscreen.write(await Offscreen.draw(CircleRenameSheet(group: g, model: sections.graphs), size: NSSize(width: 380, height: 170), look: look, settle: 0.6),
                            "\(dir)/circles-\(name)-rename-\(lname).png")
      }
    }
  }
}

/// Whether every refetch a test started has landed.
@MainActor private final class Landed { var all = false }
