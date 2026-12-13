import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The iPhone's circles on the shared canvas: a tap on a person opens them, a tap on a circle zooms to its people, a
/// long press offers the actions, a pinch reveals more people around the fingers; on the iPhone SE's and the Pro Max's
/// canvas, fitted and zoomed in.
@MainActor @Suite struct GraphsPhoneTests {
  /// The canvas under the bars of the iPhone SE and the Pro Max.
  nonisolated static let sizes = [CGSize(width: 375, height: 560), CGSize(width: 430, height: 800)]

  static func circles() async throws -> (GraphAnswer, GraphLayout) {
    let a = try await DemoBackend(wordDelay: 0).graph(.network(limit: GraphQuery.networkLimit))
    return (a, GraphLayout.make(a))
  }

  static func canvas(_ a: GraphAnswer, _ l: GraphLayout, size: CGSize) -> GraphCanvasModel {
    let m = GraphCanvasModel(slack: .finger, tapOpens: true, fitsShown: true)
    m.animates = false
    m.resize(size)
    m.apply(answer: a, layout: l, insets: GraphInsets(top: 40, left: 12, bottom: 16, right: 12), cover: nil, selection: nil, highlightGroup: nil)
    m.buildNow()
    return m
  }

  /// A finger's tap at [p]: down, up a moment later in the same place.
  static func tap(_ m: GraphCanvasModel, at p: CGPoint) {
    let t = Date()
    m.touchMoved(to: p, at: t)
    m.touchEnded(at: p, at: t.addingTimeInterval(0.08))
  }

  // feature: graphs.circles.zoom
  /// Every person drawn opens with a tap on their dot, fitted and zoomed in, on both iPhones.
  @Test(arguments: sizes)
  func aTapOpensThePerson(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    let m = Self.canvas(a, l, size: size)
    var opened: String?
    m.onOpen = { opened = $0.id }
    for z in [1, 2.2, 4] as [CGFloat] {
      m.fit(animated: false)
      m.zoom(toLevel: z)
      m.buildNow()
      var tapped = 0
      for d in m.scene.dots where m.bounds.insetBy(dx: 4, dy: 4).contains(d.centre) {
        // Where two dots touch, the nearer one's centre is still its own.
        opened = nil
        Self.tap(m, at: d.centre)
        #expect(opened == d.id, "\(size) × \(z): tapped \(d.id), opened \(String(describing: opened))")
        tapped += 1
      }
      #expect(tapped >= 8, "\(size) × \(z): \(tapped) people on screen")
    }
  }

  // feature: graphs.circles.zoom
  /// A pinch zooms around the fingers (what is under them stays) and shows more people; never out past the whole picture.
  @Test(arguments: sizes)
  func aPinchRevealsMorePeopleUnderTheFingers(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    let m = Self.canvas(a, l, size: size)
    let fitted = try #require(m.shown()).visible
    let at = CGPoint(x: size.width * 0.4, y: size.height * 0.45)
    let under = m.viewport.layoutPoint(at)
    m.touchMoved(to: at)
    for g in [1.2, 1.6, 2.4, 3] as [CGFloat] { m.pinchChanged(g, at: at) }
    m.pinchEnded()
    m.touchEnded(at: at)
    let now = m.viewport.screen(under)
    #expect(hypot(now.x - at.x, now.y - at.y) < 0.5, "\(size): the point under the fingers moved to \(now)")
    #expect(abs(m.zoomLevel - 3) < 0.01)
    let more = try #require(m.shown()).visible
    #expect(more.isSuperset(of: fitted) && more.count > fitted.count, "\(size): \(more.count) after \(fitted.count)")
    m.pinchChanged(0.1, at: at)
    m.pinchEnded()
    #expect(m.zoomLevel == 1)
  }

  // feature: graphs.circles.zoom, graphs.circles.names
  /// A tap on a circle's empty region picks the circle (the canvas zooms to its people); a long press offers its people,
  /// its rename and what it is made of; on a person, their page and ties.
  @Test func aCircleAndAPersonOfferTheirActions() async throws {
    let (a, l) = try await Self.circles()
    let m = Self.canvas(a, l, size: Self.sizes[0])
    var picked: GraphPick?? = .none
    m.onPick = { picked = .some($0) }
    var held: GraphPick?? = .none
    m.onLongPress = { p, _ in held = .some(p) }
    // A spot in a region with no dot or line on it.
    var spot: (Int, CGPoint)?
    for (id, d) in l.discs.sorted(by: { $0.key < $1.key }) where spot == nil {
      let c = m.screen(d.centre), r = d.radius * m.scale
      for f in stride(from: 0.3, through: 0.8, by: 0.1) {
        for t in stride(from: 0.0, to: 6.28, by: 0.5) {
          let p = CGPoint(x: c.x + cos(t) * r * f, y: c.y + sin(t) * r * f)
          if spot == nil, m.bounds.insetBy(dx: 8, dy: 8).contains(p), m.node(at: p) == nil, m.edge(at: p) == nil, m.group(at: p) == id { spot = (id, p) }
        }
      }
    }
    let (circle, p) = try #require(spot)
    Self.tap(m, at: p)
    #expect(picked == .some(.group(circle)))
    // A hold there: its actions.
    let t = Date()
    m.touchMoved(to: p, at: t)
    m.touchTick(at: t.addingTimeInterval(0.5))
    m.touchEnded(at: p, at: t.addingTimeInterval(0.6))
    #expect(held == .some(.group(circle)))
    let g = try #require(a.circle(circle))
    let actions = GraphPhoneAction.actions(for: .group(circle), in: a)
    #expect(actions.first == .showCircle(circle))
    if g.renamable { #expect(actions.contains(.rename(g.key!))) }
    #expect(a.groups.contains { $0.renamable }, "the demo has circles to rename")
    // A person: their page, and their ties when they have some.
    let n = try #require(a.nodes.first { $0.personId != nil && $0.kind != .you && !a.edges(of: $0.id).isEmpty })
    #expect(GraphPhoneAction.actions(for: .node(n.id), in: a) == [.open(n.personId!, n.name), .showTies(n.id)])
    // A line: why they are tied, and both people.
    let e = try #require(a.edges.first { $0.strong })
    let tie = GraphPhoneAction.actions(for: .edge(e.id), in: a)
    #expect(tie.first == .showTie(e.id) && tie.count >= 2)
  }

  // feature: graphs.circles.lines
  /// A tap on a line drawn picks it (its card shows why they are tied); lines not drawn are not there to tap.
  @Test func aTapOnALinePicksIt() async throws {
    let (a, l) = try await Self.circles()
    let m = Self.canvas(a, l, size: Self.sizes[1])
    var picked: GraphPick?? = .none
    m.onPick = { picked = .some($0) }
    m.zoom(toLevel: 2.2)
    m.buildNow()
    var lines = 0
    for line in m.scene.lines {
      let mid = CGPoint(x: (line.a.x + line.b.x) / 2, y: (line.a.y + line.b.y) / 2)
      guard hypot(line.a.x - line.b.x, line.a.y - line.b.y) > 80, m.bounds.insetBy(dx: 8, dy: 8).contains(mid),
            m.node(at: mid) == nil, m.edge(at: mid)?.id == line.id else { continue }
      picked = .none
      Self.tap(m, at: mid)
      #expect(picked == .some(.edge(line.id)))
      lines += 1
    }
    #expect(lines >= 2, "\(lines) lines tapped")
  }

  // feature: graphs.debug
  /// The data's health on the iPhone (Memory, shared with the Mac): each source's freshness and counts, and each kind
  /// of problem the review answers, with its fixes.
  @Test func theDataHealthAndItsFixes() async throws {
    let backend = DemoBackend(wordDelay: 0)
    let health = try await backend.graphHealth()
    #expect(!health.sources.isEmpty)
    let issues = try await backend.graphIssues()
    for kind in MemoryHome.reviewKinds {
      let items = issues.items.filter { $0.kind == kind }
      #expect(items.contains { !MemoryHome.primary($0).isEmpty }, "\(kind): a problem with its fix")
      let review = MemoryReviewModel(kind: kind, backend: backend, defaults: nil)
      await review.load()
      #expect(!review.items.isEmpty, "\(kind): the review lists them")
    }
  }
}
