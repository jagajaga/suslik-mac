import Foundation
import Testing
@testable import SuslikKit

/// The shared graph canvas without its drawing (SuslikKit's GraphViewport, GraphScene, GraphTouch), on the demo's
/// circles (250 people, as the server sends them): what a press hits at every zoom on the iPhone's and the Mac's canvas
/// sizes, that zooming and resizing keep what is under the pointer, that revealing people never moves anyone, that the
/// names never overlap, a finger's tap, pan, hold and pinch, how long a picture takes; and mutants of each, proving the
/// checks fail when the canvas is wrong.
/// feature: graphs.circles.zoom, graphs.circles.lines, graphs.circles.names
@Suite struct GraphViewportTests {
  /// The canvas on the iPhone SE (375 × 560 under its bars), the Pro Max, and the Mac's window at 900 and 1440.
  static let sizes = [CGSize(width: 375, height: 560), CGSize(width: 430, height: 800), CGSize(width: 900, height: 640), CGSize(width: 1440, height: 860)]
  static let zooms: [CGFloat] = [1, 1.5, 2.2, 4]

  static func circles() async throws -> (GraphAnswer, GraphLayout) {
    let a = try await DemoBackend(wordDelay: 0).graph(.network(limit: GraphQuery.networkLimit))
    return (a, GraphLayout.make(a))
  }

  /// The demo's people twice over (each copy in the same circle, tied like the original): about 250, the most
  /// circles ever ask for.
  static func crowd() async throws -> (GraphAnswer, GraphLayout) {
    var (a, _) = try await circles()
    let people = Set(a.nodes.filter { $0.kind == .person }.map(\.id))
    let copies = a.nodes.filter { people.contains($0.id) }.map { n -> GraphNode in
      var c = n
      c.id = n.id + "~2"; c.label = n.label + " II"; c.name = n.name + " II"; c.focus = false; c.pin = nil
      return c
    }
    let ties = a.edges.filter { people.contains($0.source) && people.contains($0.target) }.map { e -> GraphEdge in
      var c = e
      c.source = e.source + "~2"; c.target = e.target + "~2"
      return c
    }
    a.nodes += copies
    a.edges += ties
    return (a, GraphLayout.make(a))
  }

  static func viewport(_ a: GraphAnswer, _ l: GraphLayout, _ size: CGSize, slack: GraphSlack = .pointer) -> GraphViewport {
    var v = GraphViewport()
    v.slack = slack
    v.resize(to: size)
    v.set(answer: a, layout: l)
    return v
  }

  // MARK: the checks (each returns what is wrong; the mutants below prove they can say so)

  /// Every dot drawn is what a press on it picks: at its centre, and two thirds of its radius out each way (unless a
  /// dot drawn nearer that point is the right answer there). The dots come from the scene (what is drawn), the answer
  /// from [pick] (what a press hits): the same numbers or a failure.
  static func hitFailures(_ v: GraphViewport, pick: (CGPoint) -> GraphPick?) -> [String] {
    let dots = GraphScene.build(v).dots
    var out: [String] = []
    for d in dots where v.bounds.insetBy(dx: 2, dy: 2).contains(d.centre) {
      for (dx, dy) in [(0.0, 0.0), (0.66, 0.0), (-0.66, 0.0), (0.0, 0.66), (0.0, -0.66)] as [(CGFloat, CGFloat)] {
        let p = CGPoint(x: d.centre.x + dx * d.radius, y: d.centre.y + dy * d.radius)
        // The dot drawn nearest p among those whose reach (radius and slack) covers it: the one a press there picks.
        let reach = dots.filter { hypot($0.centre.x - p.x, $0.centre.y - p.y) <= $0.radius + v.slack.dot }
        guard let want = reach.min(by: { hypot($0.centre.x - p.x, $0.centre.y - p.y) < hypot($1.centre.x - p.x, $1.centre.y - p.y) }) else { continue }
        let got = pick(p)
        if got != .node(want.id) { out.append("\(want.id) at \(p): picked \(String(describing: got))") }
      }
    }
    return out
  }

  /// Zooming around a point keeps the layout point under it where it is (what is under his fingers stays there).
  static func anchorFailures(_ v: GraphViewport, zoom: (inout GraphViewport, CGFloat, CGPoint) -> Void) -> [String] {
    var out: [String] = []
    for p in [CGPoint(x: v.size.width * 0.3, y: v.size.height * 0.4), CGPoint(x: v.size.width * 0.8, y: v.size.height * 0.75)] {
      for f in [1.25, 2, 0.8] as [CGFloat] {
        var w = v
        let before = w.layoutPoint(p)
        zoom(&w, f, p)
        let after = w.screen(before)
        if hypot(after.x - p.x, after.y - p.y) > 0.01 { out.append("× \(f) at \(p): moved to \(after)") }
      }
    }
    return out
  }

  /// Nobody moves as he zooms: every two people keep their positions relative to each other, scaled by the zoom.
  static func stabilityFailures(_ before: [String: CGPoint], _ after: [String: CGPoint], k: CGFloat) -> [String] {
    guard let first = before.keys.sorted().first, let o0 = before[first], let o1 = after[first] else { return ["nobody"] }
    var out: [String] = []
    for (id, b) in before {
      guard let a = after[id] else { out.append("\(id) gone"); continue }
      if abs((a.x - o1.x) - (b.x - o0.x) * k) > 0.01 || abs((a.y - o1.y) - (b.y - o0.y) * k) > 0.01 { out.append("\(id) moved") }
    }
    return out
  }

  /// Names never overlap each other or a title, never leave the canvas, never cover a dot drawn but their own. (A
  /// name that must show, the picked one's, is shown whatever it covers: left out.)
  static func labelFailures(_ s: GraphScene) -> [String] {
    var out: [String] = []
    let bounds = CGRect(origin: .zero, size: s.size)
    for (i, l) in s.labels.enumerated() where l.font != .strong {
      if !bounds.contains(l.rect) { out.append("\(l.id) leaves the canvas") }
      for m in s.labels[(i + 1)...] where m.font != .strong && l.rect.intersects(m.rect) { out.append("\(l.id) overlaps \(m.id)") }
      for t in s.titles where l.rect.intersects(t.rect) { out.append("\(l.id) covers title \(t.id)") }
      for d in s.dots where d.id != l.id && GraphLabels.circle(d.centre, d.radius, hits: l.rect) { out.append("\(l.id) covers \(d.id)") }
    }
    return out
  }

  // MARK: hit-testing

  /// A press on any dot drawn picks it, at every zoom, on the iPhone's and the Mac's canvas, for a finger and a pointer.
  @Test(arguments: sizes)
  func aPressPicksTheDotDrawnThere(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    for slack in [GraphSlack.pointer, .finger] {
      var v = Self.viewport(a, l, size, slack: slack)
      for z in Self.zooms {
        v.fit(animated: false)
        v.zoom(toLevel: z)
        let drawn = GraphScene.build(v).dots.filter { v.bounds.contains($0.centre) }.count
        #expect(drawn >= 10, "\(size) × \(z): \(drawn) dots on screen")
        let bad = Self.hitFailures(v) { v.pick(at: $0) }
        #expect(bad.isEmpty, "\(size) × \(z) \(slack): \(bad.prefix(5))")
      }
    }
  }

  /// Only what is drawn is hit: a person still to reveal is not there to press, nor a line not drawn.
  @Test func hiddenPeopleAndLinesAreNotHit() async throws {
    let (a, l) = try await Self.circles()
    for size in Self.sizes {
      let v = Self.viewport(a, l, size, slack: .finger)
      let shown = try #require(v.shown)
      var hidden = 0
      for n in a.nodes where !shown.visible.contains(n.id) {
        guard let c = v.screen(n.id), v.bounds.contains(c) else { continue }
        hidden += 1
        #expect(v.node(at: c)?.id != n.id, "\(size): the hidden \(n.id) was hit")
      }
      #expect(hidden > 0, "\(size): someone is still to reveal")
      for e in a.edges where !shown.lines.contains(e.id) {
        guard let p = v.screen(e.source), let q = v.screen(e.target) else { continue }
        let m = CGPoint(x: (p.x + q.x) / 2, y: (p.y + q.y) / 2)
        #expect(v.edge(at: m)?.id != e.id, "\(size): the undrawn \(e.id) was hit")
      }
    }
  }

  /// A fingertip reaches a small dot from a little way off; the pointer needs to be on it.
  @Test func aFingerIsMoreForgivingThanAPointer() async throws {
    let (a, l) = try await Self.circles()
    var tried = 0
    for z in Self.zooms {
      var finger = Self.viewport(a, l, CGSize(width: 375, height: 560), slack: .finger)
      var pointer = Self.viewport(a, l, CGSize(width: 375, height: 560), slack: .pointer)
      finger.zoom(toLevel: z)
      pointer.zoom(toLevel: z)
      let dots = GraphScene.build(finger).dots
      // A point 10 points past a dot's edge, with no other dot (nor its finger's reach) anywhere near it.
      for d in dots {
        for (dx, dy) in [(1.0, 0.0), (-1.0, 0.0), (0.0, 1.0), (0.0, -1.0)] {
          let p = CGPoint(x: d.centre.x + dx * (d.radius + 10), y: d.centre.y + dy * (d.radius + 10))
          guard finger.bounds.insetBy(dx: 20, dy: 20).contains(p),
                dots.allSatisfy({ $0.id == d.id || hypot($0.centre.x - p.x, $0.centre.y - p.y) > $0.radius + 30 }) else { continue }
          tried += 1
          #expect(finger.node(at: p)?.id == d.id, "zoom \(z): a finger 10 points off \(d.id) misses it")
          #expect(pointer.node(at: p) == nil, "zoom \(z): a pointer 10 points off \(d.id) hits \(pointer.node(at: p)?.id ?? "")")
        }
      }
    }
    #expect(tried > 0, "no dot stood alone at any zoom")
  }

  // MARK: zoom and the pointer

  /// The point under the pointer (or between the fingers) stays there as he zooms, at every size and every zoom.
  @Test(arguments: sizes)
  func zoomingKeepsWhatIsUnderThePointer(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, size)
    for z in [1.5, 2.2, 4] as [CGFloat] {
      v.fit(animated: false)
      v.zoom(toLevel: z)
      let bad = Self.anchorFailures(v) { w, f, p in w.zoom(by: f, around: p) }
      #expect(bad.isEmpty, "\(size) × \(z): \(bad)")
    }
  }

  /// The canvas point of a layout point and back are the same point, panned, zoomed, in a column layout (meetings:
  /// stretched across) too.
  @Test func screenAndLayoutPointsRoundTrip() async throws {
    let (a, l) = try await Self.circles()
    let m = try await DemoBackend(wordDelay: 0).graph(.meetings(days: 60))
    for (answer, layout) in [(a, l), (m, GraphLayout.make(m))] {
      for size in Self.sizes {
        var v = Self.viewport(answer, layout, size)
        for step in 0..<3 {
          if step == 1 { v.zoom(by: 1.7, around: CGPoint(x: 40, y: 50)) }
          if step == 2 { v.pan(by: CGSize(width: -33, height: 21)) }
          for q in [CGPoint(x: 0, y: 0), CGPoint(x: 120, y: -80), CGPoint(x: -300, y: 410)] {
            let back = v.layoutPoint(v.screen(q))
            #expect(hypot(back.x - q.x, back.y - q.y) < 0.001, "\(answer.view) \(size) step \(step): \(q) came back as \(back)")
          }
        }
      }
    }
  }

  /// A resize keeps the middle of what he looks at in the middle.
  @Test func aResizeKeepsWhatHeLooksAt() async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, CGSize(width: 900, height: 640))
    v.zoom(by: 2, around: CGPoint(x: 300, y: 200))
    let middle = v.layoutPoint(CGPoint(x: 450, y: 320))
    v.resize(to: CGSize(width: 1440, height: 860))
    let now = v.screen(middle)
    #expect(hypot(now.x - 720, now.y - 430) < 0.01, "\(now)")
  }

  // MARK: revealing and stability

  /// Zooming in shows more people by rank, never fewer, and nobody moves; zooming out hides them again.
  @Test(arguments: sizes)
  func zoomingRevealsWithoutMovingAnyone(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, size)
    let fitted = try #require(v.shown).visible
    for n in a.nodes where n.meta.lead { #expect(fitted.contains(n.id), "\(size): lead \(n.id)") }
    let before = Dictionary(uniqueKeysWithValues: a.nodes.map { ($0.id, v.screen($0.id)!) })
    var last = fitted
    for z in [1.5, 2.2, 3, 4] as [CGFloat] {
      v.zoom(toLevel: z)
      let now = try #require(v.shown).visible
      #expect(now.isSuperset(of: last) && (now.count > last.count || now.count == a.nodes.count), "\(size) × \(z): \(now.count) after \(last.count)")
      let after = Dictionary(uniqueKeysWithValues: a.nodes.map { ($0.id, v.screen($0.id)!) })
      #expect(Self.stabilityFailures(before, after, k: v.scale / v.fitScale).isEmpty, "\(size) × \(z)")
      last = now
    }
    v.fit(animated: false)
    #expect(v.shown?.visible == fitted && v.zoomLevel == 1)
    v.zoom(by: 0.2)
    #expect(v.zoomLevel == 1, "never below the whole picture")
  }

  /// A rename (the same people, a new answer) keeps the picture where it is; a new answer is fitted.
  @Test func aRenameKeepsThePicture() async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, CGSize(width: 430, height: 800))
    v.zoom(by: 2.5, around: CGPoint(x: 100, y: 300))
    let g = try #require(a.groups.first { $0.key != nil })
    let spot = v.screen(a.nodes[0].id), z = v.zoomLevel
    let fresh = v.set(answer: a.renamed(GraphCircleName(key: g.key!, label: "Renamed", nameSource: "owner")), layout: l)
    #expect(!fresh && v.screen(a.nodes[0].id) == spot && v.zoomLevel == z)
  }

  /// A circle picked zooms to its people, clear of the card along the bottom (the iPhone) or the panel beside (the Mac).
  @Test(arguments: sizes)
  func aCircleFrameItsPeopleClearOfTheCard(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, size, slack: .finger)
    let g = try #require(a.groups.max { a.ownMembers(of: $0.circleId).count < a.ownMembers(of: $1.circleId).count })
    let wide = size.width >= 640
    v.cover = wide ? .trailing(324) : .bottom(220)
    v.select(.group(g.circleId))
    #expect(v.focusedGroup == g.circleId && v.zoomLevel >= 1)
    let free = wide ? CGRect(x: 0, y: 0, width: size.width - 324, height: size.height) : CGRect(x: 0, y: 0, width: size.width, height: size.height - 220)
    for id in a.ownMembers(of: g.circleId) {
      let p = try #require(v.screen(id))
      #expect(free.contains(p), "\(size): \(id) at \(p) is off screen or under the card")
      #expect(v.shown?.visible.contains(id) == true)
    }
    v.select(nil)
    #expect(v.focusedGroup == nil && v.zoomLevel == 1)
  }

  /// The iPhone's card measures itself after it shows: as it grows, what is picked moves out from under it (a circle
  /// is framed again above it, a tie or a person moves up).
  @Test func whatIsPickedStaysClearOfACardThatGrows() async throws {
    let (a, l) = try await Self.circles()
    let size = CGSize(width: 375, height: 560)
    var v = Self.viewport(a, l, size, slack: .finger)
    let g = try #require(a.groups.max { a.ownMembers(of: $0.circleId).count < a.ownMembers(of: $1.circleId).count })
    v.cover = .bottom(12)
    v.select(.group(g.circleId))
    v.cover = .bottom(240)
    for id in a.ownMembers(of: g.circleId) {
      let p = try #require(v.screen(id))
      #expect(p.y <= size.height - 240, "\(id) at \(p) is under the card")
    }
    // The lowest person picked with a small card, then the card grows.
    var w = Self.viewport(a, l, size, slack: .finger)
    let low = try #require(a.nodes.filter { w.isShown($0.id) }.max { (w.screen($0.id)?.y ?? 0) < (w.screen($1.id)?.y ?? 0) })
    w.cover = .bottom(12)
    w.select(.node(low.id))
    w.cover = .bottom(300)
    let p = try #require(w.screen(low.id))
    #expect(p.y <= size.height - 300, "\(low.id) at \(p) is under the card")
  }

  /// The iPhone opens the circles fitted to the people they show (not small in the middle of everyone's places):
  /// they fill the visible area, within its padding; the Mac fits everyone's places as before.
  @Test(arguments: [CGSize(width: 375, height: 560), CGSize(width: 430, height: 800)])
  func thePhoneOpensFittedToWhoIsShown(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    func fitted(_ shown: Bool) -> GraphViewport {
      var v = GraphViewport()
      v.fitsShown = shown
      v.setInsets(GraphInsets(top: 40, left: 12, bottom: 16, right: 12))
      v.resize(to: size)
      _ = v.set(answer: a, layout: l)
      return v
    }
    let v = fitted(true), mac = fitted(false)
    #expect(v.zoomLevel == 1)
    #expect(v.shown?.visible == mac.shown?.visible, "\(size): the same people at the fitted zoom")
    let dots = try #require(v.shown?.visible.compactMap { v.screen($0) })
    let box = GraphLayout.box(dots)
    let room = v.room
    #expect(room.insetBy(dx: 20, dy: 20).contains(box), "\(size): \(box) leaves \(room)")
    let fill = max(box.width / room.width, box.height / room.height)
    #expect(fill > 0.55, "\(size): the people fill \(Int(fill * 100))% of the visible area")
    let macBox = GraphLayout.box(try #require(mac.shown?.visible.compactMap { mac.screen($0) }))
    #expect(box.width > macBox.width * 1.2, "\(size): no bigger than fitting everyone's places")
  }

  // MARK: names

  /// Names never overlap, leave the canvas or cover a dot, at every size and zoom; more of them as he zooms in.
  @Test(arguments: sizes)
  func namesFitAtEveryZoom(size: CGSize) async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, size)
    var counts: [Int] = []
    for z in [1, 2.2, 4] as [CGFloat] {
      v.fit(animated: false)
      v.zoom(toLevel: z)
      let s = GraphScene.build(v)
      let bad = Self.labelFailures(s)
      #expect(bad.isEmpty, "\(size) × \(z): \(bad.prefix(5))")
      for t in s.labels { #expect(v.shown?.visible.contains(t.id) == true, "\(size) × \(z): a name for the hidden \(t.id)") }
      counts.append(s.labels.count)
      if z == 1 {
        let onScreen = s.dots.filter { v.bounds.contains($0.centre) }.count
        #expect(s.labels.count * 2 >= onScreen, "\(size): \(s.labels.count) of \(onScreen) named fitted")
      }
    }
    #expect(counts[1] >= counts[0], "\(size): \(counts)")
  }

  /// A scene built for an older picture is moved with it: each dot to its node's place now, each name with its dot.
  @Test func anOlderSceneFollowsThePicture() async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, CGSize(width: 375, height: 560))
    v.zoom(toLevel: 2.2)
    let s = GraphScene.build(v)
    v.zoom(by: 1.3, around: CGPoint(x: 120, y: 260))
    v.pan(by: CGSize(width: 17, height: -9))
    #expect(!s.isCurrent(for: v))
    for d in s.dots {
      let want = try #require(v.screen(d.id)), got = s.map(d.centre, to: v)
      #expect(hypot(want.x - got.x, want.y - got.y) < 0.01, "\(d.id)")
    }
    for t in s.labels {
      let r = s.rect(t, in: v), c = try #require(v.screen(t.id))
      #expect(abs((r.minX - c.x) - (t.rect.minX - t.anchor.x)) < 0.01 && abs((r.minY - c.y) - (t.rect.minY - t.anchor.y)) < 0.01, "\(t.id)")
    }
  }

  // MARK: fingers

  @Test func aTapIsAQuickPressInPlace() {
    let t0 = Date()
    var t = GraphTouch()
    #expect(t.moved(to: CGPoint(x: 100, y: 100), at: t0) == nil)
    #expect(t.moved(to: CGPoint(x: 103, y: 101), at: t0.addingTimeInterval(0.05)) == nil, "inside the slop")
    #expect(t.ended(at: CGPoint(x: 103, y: 101), at: t0.addingTimeInterval(0.1)) == .tap(CGPoint(x: 100, y: 100)))
    // Too slow: no tap (and no long press without its tick).
    var slow = GraphTouch()
    _ = slow.moved(to: CGPoint(x: 10, y: 10), at: t0)
    #expect(slow.ended(at: CGPoint(x: 10, y: 10), at: t0.addingTimeInterval(0.6)) == nil)
  }

  @Test func aDragPansWithTheFingerFromWhereItStarted() {
    let t0 = Date()
    var t = GraphTouch()
    _ = t.moved(to: CGPoint(x: 100, y: 100), at: t0)
    #expect(t.moved(to: CGPoint(x: 112, y: 100), at: t0.addingTimeInterval(0.02)) == .pan(CGSize(width: 12, height: 0)), "the slop is not lost")
    #expect(t.moved(to: CGPoint(x: 120, y: 95), at: t0.addingTimeInterval(0.04)) == .pan(CGSize(width: 8, height: -5)))
    #expect(t.tick(at: t0.addingTimeInterval(1)) == nil, "a pan is no long press")
    #expect(t.ended(at: CGPoint(x: 120, y: 95), at: t0.addingTimeInterval(0.1)) == nil, "a pan is no tap")
  }

  @Test func aHoldIsALongPressOnce() {
    let t0 = Date()
    var t = GraphTouch()
    _ = t.moved(to: CGPoint(x: 50, y: 60), at: t0)
    #expect(t.tick(at: t0.addingTimeInterval(0.2)) == nil)
    #expect(t.tick(at: t0.addingTimeInterval(0.5)) == .longPress(CGPoint(x: 50, y: 60)))
    #expect(t.tick(at: t0.addingTimeInterval(0.9)) == nil, "once")
    #expect(t.moved(to: CGPoint(x: 80, y: 60), at: t0.addingTimeInterval(1)) == nil, "held: no pan after it")
    #expect(t.ended(at: CGPoint(x: 50, y: 60), at: t0.addingTimeInterval(1.1)) == nil, "held: no tap after it")
  }

  @Test func aPinchCancelsTheTapAndThePanGoesOnWithoutAJump() {
    let t0 = Date()
    var t = GraphTouch()
    _ = t.moved(to: CGPoint(x: 100, y: 100), at: t0)
    t.pinchBegan()
    #expect(t.moved(to: CGPoint(x: 160, y: 140), at: t0.addingTimeInterval(0.1)) == nil, "no pan while pinching")
    #expect(t.tick(at: t0.addingTimeInterval(1)) == nil)
    t.pinchEnded()
    #expect(t.moved(to: CGPoint(x: 163, y: 141), at: t0.addingTimeInterval(0.2)) == .pan(CGSize(width: 3, height: 1)), "from where the finger was")
    #expect(t.ended(at: CGPoint(x: 100, y: 100), at: t0.addingTimeInterval(0.25)) == nil)
  }

  // MARK: performance

  /// A picture of all 250 people (the scene: who is drawn, what is named where) is quick enough to build each frame
  /// of a pinch in the background: the canvas never waits for it on the main thread, but a slow build would show
  /// stale names for long. On the Mac builder, debug build: well under a frame budget's few times.
  /// Timed by this thread's CPU time, not the clock: the Mac builder runs other jobs beside the tests (a release
  /// build, an iPhone simulator), and while this thread waits for a core the clock runs on (mac#72, 2026-12-14: 154 ms
  /// on the clock in a busy minute). Each scene's time is the median of `timedRuns` builds, so one slow build (the
  /// thread moved to a slower core part-way) does not decide it; the budget holds for the slowest scene.
  @Test func aSceneOf250PeopleIsQuick() async throws {
    let (a, l) = try await Self.crowd()
    #expect(a.nodes.count >= 250, "\(a.nodes.count) people")
    var worst = 0.0
    for size in Self.sizes {
      var v = Self.viewport(a, l, size)
      for z in Self.zooms {
        v.zoom(toLevel: z)
        var cpu: [Double] = [], clock: [Double] = []
        for _ in 0..<Self.timedRuns {
          let start = Date()
          cpu.append(Self.threadMs { _ = GraphScene.build(v, hover: GraphHover(), dark: true) })
          clock.append(Date().timeIntervalSince(start) * 1000)
        }
        let ms = Self.median(cpu)
        worst = max(worst, ms)
        print("scene \(Int(size.width))×\(Int(size.height)) zoom \(z): \(String(format: "%.1f", ms)) ms of CPU "
              + "(\(String(format: "%.1f", Self.median(clock))) ms on the clock), \(v.shown?.visible.count ?? 0) shown")
      }
    }
    #expect(worst < 60, "the slowest scene took \(worst) ms of CPU (the median of \(Self.timedRuns) builds)")
  }

  /// How many times each scene is built and timed.
  static let timedRuns = 7

  static func median(_ xs: [Double]) -> Double { xs.sorted()[xs.count / 2] }

  /// The CPU time this thread spends in `work`, in milliseconds.
  static func threadMs(_ work: () -> Void) -> Double {
    var a = timespec(), b = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &a)
    work()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &b)
    return Double(b.tv_sec - a.tv_sec) * 1000 + Double(b.tv_nsec - a.tv_nsec) / 1e6
  }

  // MARK: mutants: each check fails when the canvas is wrong

  /// A press read in screen pixels while the canvas lays out in its own (an app-wide zoom of 12%), or
  /// a press half a dot off: the hit check sees it.
  @Test func theHitCheckCatchesAPointerMismatch() async throws {
    let (a, l) = try await Self.circles()
    let v = Self.viewport(a, l, CGSize(width: 900, height: 640))
    #expect(!Self.hitFailures(v) { v.pick(at: CGPoint(x: $0.x * 1.12, y: $0.y * 1.12)) }.isEmpty)
    #expect(!Self.hitFailures(v) { v.pick(at: CGPoint(x: $0.x + 9, y: $0.y)) }.isEmpty)
    // A press tested against an older picture than the one drawn (the fitted one, the canvas zoomed in): caught.
    var zoomed = v
    zoomed.zoom(toLevel: 2.2, around: CGPoint(x: 300, y: 300))
    #expect(!Self.hitFailures(zoomed) { v.pick(at: $0) }.isEmpty)
  }

  /// A zoom around the view's middle instead of the pointer, or a scale applied after moving the centre: caught.
  @Test func theAnchorCheckCatchesAZoomAroundTheWrongPoint() async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, CGSize(width: 375, height: 560))
    v.zoom(toLevel: 2)
    #expect(!Self.anchorFailures(v) { w, f, _ in w.zoom(by: f) }.isEmpty)
    #expect(!Self.anchorFailures(v) { w, f, p in w.zoom(by: f, around: CGPoint(x: p.x + 20, y: p.y)) }.isEmpty)
  }

  /// People nudged as the zoom changes (a layout that depended on the zoom): caught.
  @Test func theStabilityCheckCatchesPeopleMoving() async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, CGSize(width: 900, height: 640))
    let before = Dictionary(uniqueKeysWithValues: a.nodes.map { ($0.id, v.screen($0.id)!) })
    v.zoom(toLevel: 2.2)
    var after = Dictionary(uniqueKeysWithValues: a.nodes.map { ($0.id, v.screen($0.id)!) })
    #expect(Self.stabilityFailures(before, after, k: v.scale / v.fitScale).isEmpty)
    let someone = try #require(after.keys.sorted().last)
    after[someone]!.x += 1.5
    #expect(Self.stabilityFailures(before, after, k: v.scale / v.fitScale) == ["\(someone) moved"])
  }

  /// Names put beside their dots without looking at the others: the name check sees them overlap.
  @Test func theNameCheckCatchesOverlaps() async throws {
    let (a, l) = try await Self.circles()
    var v = Self.viewport(a, l, CGSize(width: 375, height: 560))
    v.zoom(toLevel: 4)
    var s = GraphScene.build(v)
    #expect(Self.labelFailures(s).isEmpty)
    // Everyone visible named to the right of their dot, as if no other name or dot were there.
    s.labels = s.dots.map { d in
      let r = CGRect(x: d.centre.x + d.radius + 4, y: d.centre.y - 7, width: 70, height: 14)
      return GraphScene.Text(id: d.id, string: d.id, font: .label, origin: r.origin, rect: r, anchor: d.centre, ink: .label, halo: 5, maxWidth: nil, underline: nil)
    }
    #expect(!Self.labelFailures(s).isEmpty)
  }
}
