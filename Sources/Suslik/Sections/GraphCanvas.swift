import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

// feature: graphs
/// The canvas's colours: SuslikUI's GraphColors as AppKit colours (the same system colours, slot by slot).
extension GraphColors {
  static let slots: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPink, .systemPurple, .systemTeal, .systemYellow, .systemBrown]
  static func ns(_ slot: Int) -> NSColor { slots.indices.contains(slot) ? slots[slot] : .systemGray }
}

/// What a click picked on the canvas.
enum GraphPick: Hashable {
  case node(String)
  case edge(String)
  /// A circle (its title or its region): where it comes from and who is in it.
  case group(Int)
}

extension GraphText {
  /// The hover card for a dot or a tie: who or what it is, then why it is here (its strongest evidence).
  static func tooltip(_ pick: GraphPick, in a: GraphAnswer) -> [String] {
    switch pick {
    case .node(let id):
      guard let n = a.node(id) else { return [] }
      var out = [n.kind == .you ? String(localized: "You") : n.name]
      if a.ranked {
        // His circles (their own first), when he was last in touch, what puts them there.
        let cs = n.meta.circles.compactMap { a.circle($0)?.label }
        if !cs.isEmpty { out.append(cs.joined(separator: " · ")) }
        if let l = n.meta.last { out.append(String(localized: "In touch \(day(l))")) }
        out.append(contentsOf: sorted(n.evidence).prefix(2).map(line))
        return out
      }
      if let s = subtitle(n, in: a), s != out[0] { out.append(s) }
      if !n.evidence.isEmpty {
        out.append(contentsOf: sorted(n.evidence).prefix(2).map(line))
      } else {
        // Its tie to each subject (him, them), in a line each.
        for s in a.nodes where (s.focus || s.kind == .you) && s.id != n.id {
          guard let e = a.edges.first(where: { $0.touches(n.id) && $0.touches(s.id) }), let first = evidence(e).first else { continue }
          out.append((s.kind == .you ? String(localized: "With you") : s.name) + ": " + first)
        }
        if out.count < 3, let d = n.detail { out.append(d) }
      }
      if n.kind == .meeting, n.name != n.label, !out.contains(n.name) { out.insert(n.name, at: 1) }
      return out
    case .group(let id):
      guard let g = a.groups.first(where: { ($0.circle ?? $0.id) == id }) else { return [] }
      var out = [circleTitle(g)]
      if let t = circleSubtitle(g) { out.append(t) }
      out.append(circleKind(g))
      if let n = g.size { out.append(people(n)) }
      out.append(contentsOf: sorted(g.evidence).prefix(2).map(line))
      return out
    case .edge(let id):
      guard let e = a.edges.first(where: { $0.id == id }) else { return [] }
      let name: (String) -> String = { i in a.node(i).map { $0.kind == .you ? String(localized: "You") : $0.name } ?? i }
      return [name(e.source) + " — " + name(e.target), strength(e.strong)] + evidence(e).prefix(3)
    }
  }
}

/// Where the details panel covers the canvas while something is picked: its right side (that wide) or its bottom
/// (that tall).
enum GraphCover: Equatable {
  case trailing(CGFloat)
  case bottom(CGFloat)
}

/// The zoom buttons' way into the canvas (they live in SwiftUI, the canvas in AppKit).
@MainActor final class GraphCanvasControl {
  weak var view: GraphCanvasView?
  func zoomIn() { view?.zoom(by: 1.25, animated: true) }
  func zoomOut() { view?.zoom(by: 0.8, animated: true) }
  func fit() { view?.fit(animated: true) }
}

/// A graph answer, drawn: ties as lines, people as dots coloured by circle, places and meetings as squares, topics
/// as rings; the labels that fit. Scroll or drag to move it, pinch (or ⌘-scroll) to zoom, hover to see a dot's ties,
/// click for its details, double-click a person to centre the graph on them. The dots keep their size at any zoom
/// (as a map's pins do); only the distances scale.
///
/// Circles (feature: graphs.circles.zoom, graphs.circles.lines; owner, 2026-11-19: "show lines, make it more
/// interactive and if I zoom in show more people"): semantic zoom (GraphReveal). The fitted picture shows about 30 of
/// his people (each circle's two leads among them); zooming in (pinch, ⌘-scroll, the buttons, a double-click on empty
/// space) reveals more by rank, with their names where they fit and their strongest lines; zooming out hides them.
/// Everyone is laid out once, so revealing never moves a dot. Each circle is a faint flat region. A click on a dot
/// lights it, its ties and its neighbours (the rest dim); on a line, its evidence; on a circle's region or title, the
/// view zooms to its people and names them all; on empty space, everything clears.
final class GraphCanvasView: NSView {
  var answer: GraphAnswer? {
    didSet {
      guard answer != oldValue else { return }
      revealCache = nil
      // The same people (a rename, a fresh copy of the same answer): what he looks at stays where it is.
      if let a = answer, let o = oldValue, a.view == o.view, a.nodes.map(\.id) == o.nodes.map(\.id) { prepareReveal(); needsDisplay = true; return }
      hovered = nil; hoveredEdge = nil; focusedGroup = nil; userMoved = false
      prepareReveal()
      fit(animated: false)
    }
  }
  var layout: GraphLayout? { didSet { if layout != oldValue { points = layout?.points ?? [:]; revealCache = nil; userMoved = false; fit(animated: false) } } }
  var selection: GraphPick? {
    didSet {
      guard selection != oldValue else { return }
      revealCache = nil
      needsDisplay = true
      if answer?.ranked == true {
        switch selection {
        case .group(let g)?:
          focusedGroup = g
          focus(on: g, animated: animateFocus)
          return
        case nil where focusedGroup != nil:
          // Cleared: back to the whole picture.
          focusedGroup = nil
          fit(animated: animateFocus)
          return
        default: break
        }
      }
      keepPickedInSight()
    }
  }
  /// Circles: the circle zoomed to (its people all shown and named); kept while one of them is picked.
  private(set) var focusedGroup: Int? { didSet { if focusedGroup != oldValue { revealCache = nil; needsDisplay = true } } }
  /// Moves to a circle glide (off in tests and offscreen pictures).
  var animateFocus = true
  /// Circles: how many people are on screen now, whenever it changes.
  var onShown: (Int) -> Void = { _ in }
  /// What the details panel covers while something is picked: a dot picked under it is moved out from under it (the
  /// dot he clicked stays in sight).
  var cover: GraphCover?
  /// A legend row under the pointer: its circle stands out.
  var highlightGroup: Int? { didSet { if highlightGroup != oldValue { needsDisplay = true } } }
  /// Room the floating panels take at each edge: the fitted graph stays clear of them.
  var insets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16) { didSet { if !userMoved { fit(animated: false) } } }
  /// Meeting labels say the day in the system's language, not the server's "17 Nov".
  var labelFor: (GraphNode) -> String = { $0.label }
  /// A circle's title (contexts).
  var titleFor: (GraphGroup) -> String = { $0.label }
  /// A shorter label where the full one does not fit (a meeting: its day alone).
  var shortLabelFor: (GraphNode) -> String? = { _ in nil }
  /// The hover card's lines for a dot or a tie: its name first, then who or what it is and why it is here.
  var tooltipFor: (GraphPick) -> [String] = { _ in [] }
  var onPick: (GraphPick?) -> Void = { _ in }
  /// A double-click on a person: their own network.
  var onOpen: (GraphNode) -> Void = { _ in }

  private var points: [String: CGPoint] = [:]
  private(set) var scale: CGFloat = 1
  /// The scale of the fitted picture: the circles' zoom is relative to it (1 = fitted).
  private(set) var fitScale: CGFloat = 1
  /// Column layouts (meetings) fit their width and their height each: the columns come closer in a narrow view
  /// rather than every row shrinking with them.
  private var aspect: CGFloat = 1
  /// Where the layout's centre is drawn, in the view.
  private var centre: CGPoint = .zero
  private var userMoved = false
  private var hovered: String? { didSet { if hovered != oldValue { needsDisplay = true; updateCursor() } } }
  private var hoveredEdge: String? { didSet { if hoveredEdge != oldValue { needsDisplay = true } } }
  private var hoveredGroup: Int? { didSet { if hoveredGroup != oldValue { needsDisplay = true; updateCursor() } } }
  private var dragging: (start: CGPoint, node: String?, moved: Bool, origin: CGPoint)?
  /// The labels drawn last, by node id (tests read them: nothing overlaps, nothing leaves the view).
  private(set) var drawnLabels: [String: CGRect] = [:]
  /// The hover card drawn last, and what it is for (tests read it).
  private(set) var drawnTooltip: (pick: GraphPick, rect: CGRect)?
  /// Where the pointer is (the hover card sits beside it).
  private var pointer: CGPoint?

  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override var isOpaque: Bool { true }

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(true)
    setAccessibilityRole(.image)
  }
  required init?(coder: NSCoder) { fatalError() }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for t in trackingAreas { removeTrackingArea(t) }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }

  override func setFrameSize(_ newSize: NSSize) {
    let old = frame.size
    super.setFrameSize(newSize)
    if let g = focusedGroup, old.width < 50 || old.height < 50 {
      // Shown with a circle already picked (the page rebuilt the canvas): frame it now that there is room.
      focus(on: g, animated: false)
    } else if userMoved {
      // Keep what he looked at in the middle of the view.
      centre.x += (newSize.width - old.width) / 2
      centre.y += (newSize.height - old.height) / 2
      if let f = fitted() { fitScale = f.scale }
      prepareReveal()
    } else {
      fit(animated: false)
    }
  }

  override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

  // MARK: geometry

  /// The visible area the graph is fitted into.
  private var room: CGRect {
    CGRect(x: insets.left, y: insets.top, width: max(40, bounds.width - insets.left - insets.right), height: max(40, bounds.height - insets.top - insets.bottom))
  }

  /// The fitted picture: its scale, its x stretch (columns), and where the layout's centre goes.
  private func fitted() -> (scale: CGFloat, aspect: CGFloat, centre: CGPoint)? {
    guard let layout, !points.isEmpty, bounds.width > 0 else { return nil }
    // Circles' regions count (their titles sit on top of them).
    let box = layout.discs.isEmpty ? GraphLayout.box(points.values) : layout.bounds.union(GraphLayout.box(points.values))
    // Room for the dots and the labels beside the outermost ones: a column's labels (meetings) as wide as they are,
    // elsewhere a typical label's width (they can go either side), and a line's height above and below.
    let (left, right) = labelRoom(box)
    let r = CGRect(x: room.minX + left, y: room.minY + 26, width: max(40, room.width - left - right), height: max(40, room.height - 52))
    let sx = box.width > 1 ? r.width / box.width : 4
    let sy = box.height > 1 ? r.height / box.height : 4
    var scale: CGFloat, aspect: CGFloat = 1
    if !layout.leftLabels.isEmpty {
      scale = max(0.15, min(sy, 1.6))
      aspect = max(0.3, min(1.5, sx / scale))
    } else {
      scale = max(0.15, min(sx, sy, 1.6))
    }
    return (scale, aspect, CGPoint(x: r.midX - box.midX * scale * aspect, y: r.midY - box.midY * scale))
  }

  func fit(animated: Bool) {
    guard let f = fitted() else { needsDisplay = true; return }
    fitScale = f.scale
    prepareReveal()
    aspect = f.aspect
    move(to: f.scale, centre: f.centre, animated: animated && window != nil)
    userMoved = false
  }

  // MARK: moving

  private var glide: Timer?
  private var glidePlan: (s0: CGFloat, c0: CGPoint, target: CGFloat, c: CGPoint, start: Date)?

  /// Goes to [target] scale with the layout's centre at [c]: at once, or gliding there (a third of a second, easing out).
  private func move(to target: CGFloat, centre c: CGPoint, animated: Bool) {
    glide?.invalidate(); glide = nil; glidePlan = nil
    guard animated, abs(target - scale) > 0.001 || hypot(c.x - centre.x, c.y - centre.y) > 0.5 else {
      scale = target; centre = c; needsDisplay = true; return
    }
    glidePlan = (scale, centre, target, c, Date())
    glide = Timer.scheduledTimer(withTimeInterval: 1 / 60, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.glideStep() }
    }
  }

  private func glideStep() {
    guard let p = glidePlan else { glide?.invalidate(); glide = nil; return }
    let f = min(1, CGFloat(Date().timeIntervalSince(p.start) / 0.32))
    let e = 1 - pow(1 - f, 3)
    // Scale geometrically (zooming feels even), the centre along with it.
    scale = p.s0 * pow(p.target / p.s0, e)
    centre = CGPoint(x: p.c0.x + (p.c.x - p.c0.x) * e, y: p.c0.y + (p.c.y - p.c0.y) * e)
    needsDisplay = true
    if f >= 1 { glide?.invalidate(); glide = nil; glidePlan = nil }
  }

  /// Zooms to fit circle [g]'s own people (all of them shown and named), clear of the details panel.
  func focus(on g: Int, animated: Bool) {
    guard let answer else { return }
    var ids = answer.ownMembers(of: g)
    if ids.isEmpty { ids = answer.members(of: g) }
    let ps = ids.compactMap { points[$0] }
    guard !ps.isEmpty else { return }
    if fitScale <= 0 || !userMoved, let f = fitted() { fitScale = f.scale; prepareReveal() }
    let box = GraphLayout.box(ps)
    // The free room: the view less the floating panels and the details panel.
    var free = room
    switch cover {
    case .trailing(let w)?: free.size.width = max(120, bounds.width - w - free.minX - 8)
    case .bottom(let h)?: free.size.height = max(120, bounds.height - h - free.minY - 8)
    case nil: break
    }
    // Room for names beside the outermost dots, and a line above and below.
    let mx: CGFloat = 86, my: CGFloat = 44
    let sx = box.width > 1 ? (free.width - 2 * mx) / box.width : 6
    let sy = box.height > 1 ? (free.height - 2 * my) / box.height : 6
    let target = min(6, max(fitScale, min(sx, sy)))
    aspect = 1
    let c = CGPoint(x: free.midX - box.midX * target, y: free.midY - box.midY * target)
    userMoved = true
    move(to: target, centre: c, animated: animated && window != nil)
  }

  /// The room the labels of the leftmost and rightmost dots need beside them.
  private func labelRoom(_ box: CGRect) -> (CGFloat, CGFloat) {
    guard let answer, let layout, !layout.leftLabels.isEmpty else { return (70, 70) }
    let font = NSFont.systemFont(ofSize: 11)
    var left: CGFloat = 30, right: CGFloat = 30
    for n in answer.nodes {
      guard let p = points[n.id] else { continue }
      let w = ceil((labelFor(n) as NSString).size(withAttributes: [.font: font]).width) + GraphLayout.radius(n) + 10
      if layout.leftLabels.contains(n.id) { if p.x - box.minX < 1 { left = max(left, w) } } else if box.maxX - p.x < 1 { right = max(right, w) }
    }
    // In a narrow view the labels give way first (the dots' rows stay apart): at most 45% of the width for them.
    let most = room.width * 0.45
    return left + right > most ? (left / (left + right) * most, right / (left + right) * most) : (left, right)
  }

  private func keepPickedInSight() {
    guard let cover, let answer else { return }
    let at: CGPoint?
    switch selection {
    case .node(let id)?: at = screen(id)
    case .group(let g)?: at = layout?.discs[g].map { screen($0.centre) }
    case .edge(let id)?:
      at = answer.edges.first { $0.id == id }.flatMap { e in
        guard let a = screen(e.source), let b = screen(e.target) else { return nil }
        return CGPoint(x: max(a.x, b.x), y: (a.y + b.y) / 2)
      }
    case nil: at = nil
    }
    guard let p = at else { return }
    switch cover {
    case .trailing(let w):
      let limit = bounds.width - w - 16
      guard p.x > limit, limit > 40 else { return }
      centre.x -= p.x - limit
    case .bottom(let h):
      let limit = bounds.height - h - 16
      guard p.y > limit, limit > 40 else { return }
      centre.y -= p.y - limit
    }
    userMoved = true
    needsDisplay = true
  }

  func zoom(by factor: CGFloat, around p: CGPoint? = nil, animated: Bool = false) {
    let at = p ?? CGPoint(x: room.midX, y: room.midY)
    // Circles: never smaller than the whole picture (zooming out hides people down to the fitted few).
    let lowest: CGFloat = answer?.ranked == true ? fitScale : 0.1
    let next = max(lowest, min(6, scale * factor))
    let k = next / scale
    let c = CGPoint(x: at.x - (at.x - centre.x) * k, y: at.y - (at.y - centre.y) * k)
    // (aspect stays: zooming scales both ways alike)
    userMoved = true
    move(to: next, centre: c, animated: animated && window != nil)
  }

  /// Circles: the zoom relative to the fitted picture (1 = fitted).
  var zoomLevel: CGFloat { fitScale > 0 ? scale / fitScale : 1 }

  /// Circles: [level] × the fitted scale with layout point [p] in the middle of the view (pictures).
  func look(at p: CGPoint, level: CGFloat) {
    let s = max(fitScale, min(6, level * fitScale))
    aspect = 1
    userMoved = true
    move(to: s, centre: CGPoint(x: room.midX - p.x * s, y: room.midY - p.y * s), animated: false)
  }

  /// Circles: zooms to [level] × the fitted scale around the view's middle, or around [p] (tests, pictures).
  func zoom(toLevel level: CGFloat, around p: CGPoint? = nil, animated: Bool = false) { zoom(by: level * fitScale / scale, around: p, animated: animated) }

  // MARK: semantic zoom (circles)

  /// The zoom at which each person first shows, for this window's size.
  private var revealAt: [String: Double] = [:]
  private var revealBase = 0
  private var revealCache: (key: String, visible: Set<String>, lines: Set<String>)?
  private var lastShown = -1

  private func prepareReveal() {
    guard let answer, answer.ranked else { revealAt = [:]; revealBase = 0; return }
    let base = GraphReveal.baseCount(room.size)
    guard base != revealBase || revealAt.count != answer.nodes.count else { return }
    revealBase = base
    revealAt = GraphReveal.revealScales(answer, base: base)
    revealCache = nil
  }

  private var selectedNode: String? { if case .node(let id)? = selection { id } else { nil } }

  /// Circles: who is on screen and which lines are drawn (nil: everyone and every tie, the other views).
  func shown() -> (visible: Set<String>, lines: Set<String>)? {
    guard let answer, answer.ranked else { return nil }
    if revealAt.count != answer.nodes.count { prepareReveal() }
    let z = Double(max(1, zoomLevel))
    let sel = selectedNode.flatMap { answer.node($0) != nil ? $0 : nil }
    let key = "\(z)|\(sel ?? "")|\(focusedGroup.map(String.init) ?? "")|\(revealBase)"
    if let c = revealCache, c.key == key { return (c.visible, c.lines) }
    var forced = Set(answer.nodes.filter(\.focus).map(\.id))
    if let g = focusedGroup { forced.formUnion(answer.members(of: g)) }
    if let s = sel { forced.insert(s); forced.formUnion(answer.neighbours(of: s)) }
    let v = GraphReveal.visible(revealAt, zoom: z, forced: forced)
    let l = GraphReveal.lines(answer, visible: v, zoom: z, selected: sel)
    revealCache = (key, v, l)
    return (v, l)
  }

  /// Whether a node is on screen (every node outside the circles).
  func isShown(_ id: String) -> Bool { shown()?.visible.contains(id) ?? true }

  /// A node's centre in the view.
  func screen(_ id: String) -> CGPoint? { points[id].map(screen) }
  func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: centre.x + p.x * scale * aspect, y: centre.y + p.y * scale) }

  /// Dots shrink a little when the graph is fitted into a small view, never below 70%.
  private var dotScale: CGFloat { max(0.7, min(1, scale * 1.4)) }
  func radius(_ n: GraphNode) -> CGFloat { GraphLayout.radius(n) * dotScale }

  /// The dot under [p] (the nearest, within its radius and a few points of slack).
  func node(at p: CGPoint) -> GraphNode? {
    guard let answer else { return nil }
    let vis = shown()?.visible
    var best: (GraphNode, CGFloat)?
    for n in answer.nodes {
      guard vis?.contains(n.id) ?? true, let c = screen(n.id) else { continue }
      let d = hypot(c.x - p.x, c.y - p.y)
      if d <= radius(n) + 4, d < (best?.1 ?? .infinity) { best = (n, d) }
    }
    return best?.0
  }

  /// The tie under [p]: within 5 points of its line, away from its ends' dots.
  func edge(at p: CGPoint) -> GraphEdge? {
    guard let answer else { return nil }
    let drawn = shown()?.lines
    var best: (GraphEdge, CGFloat)?
    for e in answer.edges {
      guard drawn?.contains(e.id) ?? true, let a = screen(e.source), let b = screen(e.target) else { continue }
      let d = Self.distance(p, a, b)
      if d <= 5, d < (best?.1 ?? .infinity) { best = (e, d) }
    }
    return best?.0
  }

  /// A circle's title rectangle, in the view (drawn last frame).
  private(set) var drawnTitles: [Int: CGRect] = [:]

  /// The circle under [p]: its title, or its region where no dot or tie is.
  func group(at p: CGPoint) -> Int? {
    if let t = drawnTitles.first(where: { $0.value.insetBy(dx: -3, dy: -3).contains(p) }) { return t.key }
    guard let layout else { return nil }
    // Overlapping regions: the smallest (the one inside the other).
    var best: (Int, CGFloat)?
    for (id, d) in layout.discs.sorted(by: { $0.key < $1.key }) {
      let c = screen(d.centre)
      let dist = hypot(c.x - p.x, c.y - p.y)
      if dist <= d.radius * scale, d.radius < (best?.1 ?? .infinity) { best = (id, d.radius) }
    }
    return best?.0
  }

  /// What a click at [p] picks: a dot, else a tie, else a circle.
  func pick(at p: CGPoint) -> GraphPick? {
    if let n = node(at: p) { return .node(n.id) }
    if let e = edge(at: p) { return .edge(e.id) }
    if let g = group(at: p) { return .group(g) }
    return nil
  }

  static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0.08, min(0.92, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
  }

  // MARK: pointer

  private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

  override func mouseMoved(with e: NSEvent) { hover(at: local(e)) }

  /// What is under [p] stands out and gets its hover card.
  func hover(at p: CGPoint?) {
    pointer = p
    guard let p else { hovered = nil; hoveredEdge = nil; hoveredGroup = nil; return }
    let n = node(at: p)
    hovered = n?.id
    hoveredEdge = n == nil ? edge(at: p)?.id : nil
    hoveredGroup = n == nil && hoveredEdge == nil ? group(at: p) : nil
    if hovered != nil || hoveredEdge != nil || hoveredGroup != nil { needsDisplay = true }
  }

  override func mouseExited(with e: NSEvent) { hover(at: nil); hoveredGroup = nil }

  private func updateCursor() { (hovered != nil || hoveredGroup != nil ? NSCursor.pointingHand : NSCursor.arrow).set() }

  override func mouseDown(with e: NSEvent) {
    window?.makeFirstResponder(self)
    let p = local(e)
    let n = node(at: p)
    if e.clickCount == 2, let n {
      dragging = nil
      onOpen(n)
      return
    }
    if e.clickCount == 2, answer?.ranked == true {
      // Circles: a double-click on empty space zooms in a step (more people), another, then back to the whole picture.
      dragging = nil
      zoomStep(around: p)
      return
    }
    dragging = (p, n?.id, false, n.flatMap { points[$0.id] } ?? centre)
  }

  override func mouseDragged(with e: NSEvent) {
    guard var d = dragging else { return }
    let p = local(e)
    let dx = p.x - d.start.x, dy = p.y - d.start.y
    if !d.moved, hypot(dx, dy) < 3 { return }
    d.moved = true
    dragging = d
    if let id = d.node {
      // A dot dragged stays where it is put.
      points[id] = CGPoint(x: d.origin.x + dx / (scale * aspect), y: d.origin.y + dy / scale)
      hovered = id
    } else {
      centre = CGPoint(x: d.origin.x + dx, y: d.origin.y + dy)
      userMoved = true
    }
    needsDisplay = true
    NSCursor.closedHand.set()
  }

  /// 1 → 2.2 → 4 → the whole picture.
  func zoomStep(around p: CGPoint) {
    let z = zoomLevel
    if z >= 3.5 { fit(animated: animateFocus); return }
    zoom(toLevel: z < 1.8 ? 2.2 : 4, around: p, animated: animateFocus)
  }

  override func mouseUp(with e: NSEvent) {
    defer { dragging = nil; updateCursor() }
    guard let d = dragging, !d.moved else { return }
    onPick(pick(at: local(e)))
  }

  override func scrollWheel(with e: NSEvent) {
    if e.modifierFlags.contains(.command) || !e.hasPreciseScrollingDeltas {
      // A mouse wheel (or ⌘ with the trackpad) zooms around the pointer, as Maps does.
      let delta = e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 120 : e.scrollingDeltaY / 12
      zoom(by: pow(1.25, delta), around: local(e))
      return
    }
    centre.x += e.scrollingDeltaX
    centre.y += e.scrollingDeltaY
    userMoved = true
    needsDisplay = true
  }

  override func magnify(with e: NSEvent) { zoom(by: 1 + e.magnification, around: local(e)) }

  override func keyDown(with e: NSEvent) {
    switch e.charactersIgnoringModifiers {
    case "\u{1b}": onPick(nil)
    case "+", "=": zoom(by: 1.25, animated: true)
    case "-": zoom(by: 0.8, animated: true)
    case "0": fit(animated: true)
    default: super.keyDown(with: e)
    }
  }

  override func cancelOperation(_ sender: Any?) { onPick(nil) }

  // MARK: drawing

  /// The ids that stand out (the hovered or selected dot and its ties, a legend row's circle); nil: all do.
  private var lit: Set<String>? {
    guard let answer else { return nil }
    if let g = highlightGroup { return answer.contexts ? members(g) : Set(answer.nodes.filter { $0.group == g || $0.meta.circle == g }.map(\.id)) }
    if let h = hovered { return answer.neighbours(of: h).union([h]) }
    if let eid = hoveredEdge, let e = answer.edges.first(where: { $0.id == eid }) { return [e.source, e.target] }
    if let g = hoveredGroup { return members(g) }
    switch selection {
    case .node(let id)? where answer.node(id) != nil: return answer.neighbours(of: id).union([id])
    case .edge(let eid)?: return answer.edges.first { $0.id == eid }.map { [$0.source, $0.target] }
    case .group(let g)?: return members(g)
    default: return nil
    }
  }

  /// Who is in circle [g].
  private func members(_ g: Int) -> Set<String> {
    Set((answer?.nodes ?? []).filter { $0.meta.circles.contains(g) || $0.meta.circle == g }.map(\.id))
  }

  static let background = NSColor.textBackgroundColor

  /// A tie's thickness: by its weight, and thinner when it is only a mention.
  static func lineWidth(_ e: GraphEdge, picked: Bool) -> CGFloat {
    e.strong ? (picked ? 2 : 1) + 2.6 * e.weight : (picked ? 1.6 : 0.9)
  }

  /// A tie's opacity when nothing is picked (or it is not part of what is): the strong ones clearly there.
  static func lineAlpha(_ e: GraphEdge, lit: Bool, density: Double) -> CGFloat {
    if lit { return e.strong ? 0.08 : 0.04 }
    return CGFloat(e.strong ? (0.28 + 0.4 * e.weight) * max(0.6, density) : 0.16 * density)
  }

  override func draw(_ dirtyRect: NSRect) {
    Self.background.setFill()
    bounds.fill()
    guard let answer, !points.isEmpty else { drawnLabels = [:]; return }
    if answer.ranked { drawRanked(answer); return }
    let lit = self.lit
    let byId = Dictionary(uniqueKeysWithValues: answer.nodes.map { ($0.id, $0) })

    drawDiscs(answer, lit: lit)

    // Ties: as thick as they are strong. Talking (a chat, a small group, a meeting together) is a solid line; being only
    // named together a thin dashed one. The weak first, so the strong are drawn over them; many ties each a little
    // fainter.
    let density = min(1, sqrt(80 / Double(max(80, answer.edges.count))))
    for e in answer.edges.sorted(by: { ($0.strong ? 1 : 0, $0.weight) < ($1.strong ? 1 : 0, $1.weight) }) {
      guard let a = screen(e.source), let b = screen(e.target), let s = byId[e.source], let t = byId[e.target] else { continue }
      let on = lit.map { $0.contains(e.source) && $0.contains(e.target) } ?? false
      let picked = (selection == .edge(e.id)) || hoveredEdge == e.id
      let path = NSBezierPath()
      path.move(to: a); path.line(to: b)
      path.lineWidth = Self.lineWidth(e, picked: picked)
      if !e.strong { path.setLineDash([4, 3], count: 2, phase: 0) }
      let faint = s.isIndirect || t.isIndirect
      if picked {
        NSColor.controlAccentColor.setStroke()
      } else if on {
        let c = GraphColors.ns(s.kind == .meeting || s.kind == .you ? t.group : s.group)
        c.withAlphaComponent(e.strong ? 0.85 : 0.5).setStroke()
      } else {
        NSColor.labelColor.withAlphaComponent(Self.lineAlpha(e, lit: lit != nil, density: density) * (faint ? 0.6 : 1)).setStroke()
      }
      path.stroke()
      // Him and them tied only by being named together: the line says so.
      if answer.view == "path", !e.strong, s.focus, t.focus {
        let caption = NSAttributedString(string: String(localized: "only named together"), attributes: [
          .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        let size = caption.size()
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        if hypot(b.x - a.x, b.y - a.y) > size.width + 80 {
          caption.draw(at: CGPoint(x: mid.x - size.width / 2, y: mid.y - size.height - 4))
        }
      }
    }

    // Dots, the small ones first.
    let selectedId: String? = if case .node(let id)? = selection { id } else { nil }
    for n in answer.nodes.sorted(by: { ($0.focus ? 1 : 0, $0.weight) < ($1.focus ? 1 : 0, $1.weight) }) {
      guard let c = screen(n.id) else { continue }
      let r = radius(n)
      let dim = lit.map { !$0.contains(n.id) } ?? false
      let alpha: CGFloat = (dim ? 0.35 : 1) * (n.isIndirect ? 0.5 : 1)
      let color = GraphColors.ns(n.group).withAlphaComponent(alpha)
      let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
      let shape: NSBezierPath
      switch n.kind {
      case .place, .meeting: shape = NSBezierPath(roundedRect: rect.insetBy(dx: r * 0.08, dy: r * 0.08), xRadius: r * 0.32, yRadius: r * 0.32)
      default: shape = NSBezierPath(ovalIn: rect)
      }
      if n.kind == .topic {
        // A topic is a ring: something talked about, not someone.
        Self.background.setFill(); shape.fill()
        color.withAlphaComponent(0.28 * alpha).setFill(); shape.fill()
        color.setStroke(); shape.lineWidth = 2; shape.stroke()
      } else {
        color.setFill(); shape.fill()
        // A thin edge in the background colour keeps touching dots apart.
        Self.background.withAlphaComponent(alpha).setStroke(); shape.lineWidth = 1.5; shape.stroke()
      }
      if n.kind == .you {
        let inner = NSBezierPath(ovalIn: rect.insetBy(dx: r * 0.55, dy: r * 0.55))
        Self.background.withAlphaComponent(alpha).setFill(); inner.fill()
      }
      if n.isBridge {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -3.5, dy: -3.5))
        ring.lineWidth = 1.5
        color.setStroke(); ring.stroke()
      }
      if n.id == selectedId || n.focus {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: n.isBridge ? -6.5 : -4, dy: n.isBridge ? -6.5 : -4))
        ring.lineWidth = n.id == selectedId ? 2.5 : 1.5
        (n.id == selectedId ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.55 * alpha)).setStroke()
        ring.stroke()
      }
    }
    drawLabels(answer, lit: lit, selectedId: selectedId)
    drawTooltip()
    setAccessibilityLabel(answer.title)
  }

  // MARK: drawing the circles (ranked)

  // feature: graphs.circles.zoom, graphs.circles.lines

  private var isDark: Bool { effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }

  /// A tie's width and opacity in the circles (spec §5 "How the apps draw it"): as thick and as dark as it is strong;
  /// a bridge in the link colour; the picked person's in the accent colour; dimmed ones barely there.
  static func rankedLine(_ e: GraphEdge, touched: Bool, dim: Bool, dark: Bool) -> (width: CGFloat, alpha: CGFloat, color: NSColor) {
    let w = CGFloat(e.weight)
    if touched { return (1.4 + 1.6 * w, 0.9, .controlAccentColor) }
    let width = 0.7 + 1.5 * w
    if dim { return (width, 0.07, e.bridge ? .linkColor : .secondaryLabelColor) }
    if e.bridge { return (width, (dark ? 0.5 : 0.42) + 0.2 * w, .linkColor) }
    return (width, (dark ? 0.2 : 0.16) + 0.36 * w, .secondaryLabelColor)
  }

  /// A circle's region: a flat wash of its colour (no gradient: nothing to band), stronger when it is the one zoomed to.
  static func regionAlpha(on: Bool, quiet: Bool, dark: Bool) -> CGFloat { quiet ? 0.025 : on ? 0.11 : dark ? 0.075 : 0.06 }

  private func drawRanked(_ answer: GraphAnswer) {
    guard let (vis, lines) = shown() else { return }
    if vis.count != lastShown {
      lastShown = vis.count
      let n = vis.count
      DispatchQueue.main.async { [weak self] in self?.onShown(n) }
    }
    let dark = isDark
    let sel = selectedNode.flatMap { answer.node($0) != nil ? $0 : nil }
    let near = sel.map { answer.neighbours(of: $0) } ?? []
    let focus = focusedGroup.map { Set(answer.members(of: $0)) }
    let pickedEdge: String? = if case .edge(let id)? = selection { id } else { nil }
    func outOfFocus(_ id: String) -> Bool { focus.map { !$0.contains(id) } ?? false }
    func outOfSelection(_ id: String) -> Bool { sel.map { id != $0 && !near.contains(id) } ?? false }
    func dim(_ id: String) -> Bool { outOfSelection(id) || (sel == nil && outOfFocus(id)) }

    // Regions, under everything.
    if let layout {
      let hoveredOrFocus = Set([focusedGroup, hoveredGroup, highlightGroup.flatMap { c in answer.groups.first { $0.color == c }?.circleId }].compactMap { $0 })
      for (id, d) in layout.discs.sorted(by: { $0.value.radius > $1.value.radius }) {
        guard let g = answer.circle(id) else { continue }
        let c = screen(d.centre), r = d.radius * scale
        let on = hoveredOrFocus.contains(id)
        let quiet = (focusedGroup != nil && focusedGroup != id) || (sel != nil && !on)
        let shape = NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
        GraphColors.ns(g.color).withAlphaComponent(Self.regionAlpha(on: on, quiet: quiet, dark: dark)).setFill()
        shape.fill()
        if hoveredGroup == id || focusedGroup == id {
          // The one under the pointer or zoomed to: a hairline says it is one thing to click.
          shape.lineWidth = 1
          GraphColors.ns(g.color).withAlphaComponent(0.35).setStroke()
          shape.stroke()
        }
      }
    }

    // Lines: the plain first, then bridges, then the picked and hovered person's on top.
    let hov = hovered.flatMap { vis.contains($0) ? $0 : nil }
    var todo: [(GraphEdge, Int)] = []
    for e in answer.edges where e.strong && vis.contains(e.source) && vis.contains(e.target) {
      let touched = sel.map(e.touches) ?? false
      let hoverTie = hov.map(e.touches) ?? false
      guard lines.contains(e.id) || hoverTie || e.id == pickedEdge else { continue }
      todo.append((e, e.id == pickedEdge || touched || hoverTie ? 2 : e.bridge ? 1 : 0))
    }
    for (e, layer) in todo.sorted(by: { ($0.1, $0.0.weight, $0.0.id) < ($1.1, $1.0.weight, $1.0.id) }) {
      guard let a = screen(e.source), let b = screen(e.target) else { continue }
      let touched = layer == 2
      let inFocus = focus.map { $0.contains(e.source) && $0.contains(e.target) } ?? true
      let style = Self.rankedLine(e, touched: touched, dim: !touched && (sel != nil || !inFocus), dark: dark)
      let path = NSBezierPath()
      path.move(to: a); path.line(to: b)
      path.lineWidth = style.width + (e.id == pickedEdge || e.id == hoveredEdge ? 1 : 0)
      path.lineCapStyle = .round
      style.color.withAlphaComponent(style.alpha).setStroke()
      path.stroke()
    }

    // Dots, the small ones first; dimmed ones mixed into the background (opaque: no line shows through a dot).
    for n in answer.nodes.filter({ vis.contains($0.id) }).sorted(by: { ($0.weight, $0.id) < ($1.weight, $1.id) }) {
      guard let c = screen(n.id) else { continue }
      let r = radius(n)
      let faded = dim(n.id)
      let base = GraphColors.ns(n.group)
      let color = faded ? (base.blended(withFraction: 0.72, of: Self.background) ?? base) : base
      let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
      let shape = NSBezierPath(ovalIn: rect)
      color.setFill(); shape.fill()
      Self.background.setStroke(); shape.lineWidth = 1.5; shape.stroke()
      if n.isBridge {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: -3.5, dy: -3.5))
        ring.lineWidth = 1.5
        color.setStroke(); ring.stroke()
      }
      if n.id == sel || n.focus {
        let ring = NSBezierPath(ovalIn: rect.insetBy(dx: n.isBridge ? -6.5 : -4, dy: n.isBridge ? -6.5 : -4))
        ring.lineWidth = n.id == sel ? 2.5 : 1.5
        (n.id == sel ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.55)).setStroke()
        ring.stroke()
      }
    }

    // Titles over their regions, then names: the picked, its neighbours and the zoomed-to circle's people first, then
    // by rank; each where it overlaps no other name, no title and no dot, with a little air around it.
    var titles: [String: CGRect] = [:]
    drawTitles(answer, avoid: &titles, visible: vis)
    let titleRects = Dictionary(uniqueKeysWithValues: drawnTitles.map { ("title:\($0.key)", $0.value) })
    let order = Dictionary(uniqueKeysWithValues: answer.revealOrder.enumerated().map { ($1, $0) })
    let plain = NSFont.systemFont(ofSize: 11), strong = NSFont.systemFont(ofSize: 12, weight: .semibold)
    let air: CGFloat = 3
    var requests: [GraphLabels.Request] = []
    var texts: [String: NSAttributedString] = [:]
    for n in answer.nodes where vis.contains(n.id) {
      guard let c = screen(n.id), bounds.insetBy(dx: -40, dy: -40).contains(c) else { continue }
      let must = n.focus || n.id == hov || n.id == sel
      let faded = dim(n.id)
      let text = NSAttributedString(string: labelFor(n), attributes: [
        .font: must ? strong : plain, .foregroundColor: faded ? NSColor.tertiaryLabelColor : NSColor.labelColor,
      ])
      texts[n.id] = text
      let size = text.size()
      var priority = 1000 - Double(order[n.id] ?? 999)
      if n.id == sel { priority += 30_000 } else if near.contains(n.id) { priority += 20_000 }
      if focus?.contains(n.id) == true { priority += 10_000 }
      requests.append(.init(id: n.id, anchor: c, radius: radius(n) + (n.isBridge ? 4 : 0) + (n.id == sel || n.focus ? 4 : 0),
                            size: CGSize(width: ceil(size.width) + 2 + 2 * air, height: ceil(size.height)), must: must, priority: priority))
    }
    // Names stay clear of the details panel over the canvas.
    var room = bounds.insetBy(dx: 3, dy: 3)
    switch cover {
    case .trailing(let w)? where selection != nil: room.size.width = max(40, room.width - w)
    case .bottom(let h)? where selection != nil: room.size.height = max(40, room.height - h)
    default: break
    }
    var placed = GraphLabels.place(requests, in: room, gap: 4 - air, existing: titleRects)
    for id in titleRects.keys { placed[id] = nil }
    for (id, r) in placed {
      guard let t = texts[id] else { continue }
      let at = CGPoint(x: r.minX + air + 1, y: r.minY)
      let halo = NSMutableAttributedString(attributedString: t)
      halo.addAttributes([.strokeColor: Self.background, .strokeWidth: 5, .foregroundColor: Self.background], range: NSRange(location: 0, length: halo.length))
      halo.draw(at: at)
      t.draw(at: at)
    }
    drawnLabels = placed
    drawTooltip()
    setAccessibilityLabel(answer.title)
  }

  /// The circles' regions (contexts): a faint wash of the circle's colour with a rim, its title on top.
  private func drawDiscs(_ answer: GraphAnswer, lit: Set<String>?) {
    drawnTitles = [:]
    guard let layout, !layout.discs.isEmpty else { return }
    let selectedGroup: Int? = if case .group(let g)? = selection { g } else { nil }
    for (id, d) in layout.discs.sorted(by: { $0.key < $1.key }) {
      guard let g = answer.groups.first(where: { ($0.circle ?? $0.id) == id }) else { continue }
      let c = screen(d.centre), r = d.radius * scale
      let on = selectedGroup == id || hoveredGroup == id || highlightGroup == g.color
      let quiet = lit != nil && !on
      let color = GraphColors.ns(g.color)
      let shape = NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
      color.withAlphaComponent(quiet ? 0.03 : on ? 0.16 : 0.08).setFill(); shape.fill()
      shape.lineWidth = on ? 2 : 1
      color.withAlphaComponent(quiet ? 0.15 : on ? 0.9 : 0.4).setStroke(); shape.stroke()
    }
  }

  /// The circles' titles: on top of their regions, never on each other (a lower one moves down into its region).
  private func drawTitles(_ answer: GraphAnswer, avoid: inout [String: CGRect], visible: Set<String>? = nil) {
    guard let layout, !layout.discs.isEmpty else { return }
    let dots = answer.nodes.filter { visible?.contains($0.id) ?? true }.compactMap { n in screen(n.id).map { (c: $0, r: radius(n)) } }
    let selectedGroup: Int? = if case .group(let g)? = selection { g } else { nil }
    for (id, d) in layout.discs.sorted(by: { $0.value.radius > $1.value.radius }) {
      guard let g = answer.groups.first(where: { ($0.circle ?? $0.id) == id }) else { continue }
      let c = screen(d.centre), r = d.radius * scale
      let on = selectedGroup == id || hoveredGroup == id
      let t = NSAttributedString(string: titleFor(g), attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: GraphColors.ns(g.color).blended(withFraction: g.color == 6 ? 0.5 : 0.35, of: .labelColor) ?? .labelColor,
      ])
      let size = t.size()
      let w = min(ceil(size.width) + 4, max(80, bounds.width - 12)), h = ceil(size.height)
      var rect = CGRect(x: c.x - w / 2, y: c.y - r - h - 3, width: w, height: h)
      rect.origin.x = max(4, min(rect.minX, bounds.maxX - 4 - w))
      // Clear of the other titles and of every dot: up first (off the region), then down into it.
      func free(_ r: CGRect) -> Bool {
        !avoid.values.contains { $0.intersects(r) } && !drawnTitles.values.contains { $0.intersects(r) }
          && !dots.contains { GraphLabels.circle($0.c, $0.r + 2, hits: r) } && bounds.insetBy(dx: 3, dy: 3).contains(r)
      }
      let start = rect
      var options = ([0, -1, -2, 1, 2, 3, 4, 5, 6, 7, 8] as [CGFloat]).map { start.offsetBy(dx: 0, dy: $0 * (h + 2)) }
      if answer.ranked {
        // Zoomed in, a region reaches past the view: its title goes above it only where that is on screen, else inside
        // what is visible of it, near the top; a region off screen has none (never a title pinned to the view's edge
        // over another circle).
        let natural = CGRect(x: c.x - w / 2, y: c.y - r - h - 3, width: w, height: h)
        options = bounds.insetBy(dx: 3, dy: 3).contains(natural) ? options : []
        let top = max(c.y - r + 6, bounds.minY + 6)
        for k in 0..<10 {
          let y = top + CGFloat(k) * (h + 2), mid = y + h / 2
          guard abs(mid - c.y) < r else { break }
          let half = (r * r - (mid - c.y) * (mid - c.y)).squareRoot() - 8
          let lo = max(c.x - half, bounds.minX + 4), hi = min(c.x + half - w, bounds.maxX - 4 - w)
          guard hi >= lo else { continue }
          options.append(CGRect(x: min(max(c.x - w / 2, lo), hi), y: y, width: w, height: h))
        }
        guard let pick = options.first(where: free) else { continue }
        rect = pick
      } else if let pick = options.first(where: free) {
        rect = pick
      }
      let halo = NSMutableAttributedString(attributedString: t)
      halo.addAttributes([.strokeColor: Self.background, .strokeWidth: 6, .foregroundColor: Self.background], range: NSRange(location: 0, length: halo.length))
      halo.draw(with: rect.insetBy(dx: 2, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      t.draw(with: rect.insetBy(dx: 2, dy: 0), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
      if on {
        let u = NSBezierPath()
        u.move(to: CGPoint(x: rect.minX + 2, y: rect.maxY + 1)); u.line(to: CGPoint(x: rect.maxX - 2, y: rect.maxY + 1))
        GraphColors.ns(g.color).setStroke(); u.lineWidth = 1.5; u.stroke()
      }
      drawnTitles[id] = rect
    }
  }

  /// The hover card: beside the pointer, inside the view, over everything.
  private func drawTooltip() {
    drawnTooltip = nil
    let pick: GraphPick? = hovered.map { .node($0) } ?? hoveredEdge.map { .edge($0) } ?? hoveredGroup.map { .group($0) }
    guard let pick, let at = pointer ?? hovered.flatMap(screen) else { return }
    let lines = tooltipFor(pick)
    guard !lines.isEmpty else { return }
    let text = NSMutableAttributedString()
    let para = NSMutableParagraphStyle()
    para.lineSpacing = 1
    for (i, l) in lines.prefix(5).enumerated() {
      text.append(NSAttributedString(string: (i > 0 ? "\n" : "") + l, attributes: [
        .font: i == 0 ? NSFont.systemFont(ofSize: 12, weight: .semibold) : NSFont.systemFont(ofSize: 11),
        .foregroundColor: i == 0 ? NSColor.labelColor : NSColor.secondaryLabelColor,
        .paragraphStyle: para,
      ]))
    }
    let maxWidth = min(320, bounds.width - 24)
    let size = text.boundingRect(with: CGSize(width: maxWidth, height: 400), options: [.usesLineFragmentOrigin, .usesFontLeading]).size
    let w = ceil(size.width) + 20, h = ceil(size.height) + 14
    var r = CGRect(x: at.x + 14, y: at.y + 16, width: w, height: h)
    if r.maxX > bounds.maxX - 6 { r.origin.x = at.x - 14 - w }
    if r.maxY > bounds.maxY - 6 { r.origin.y = at.y - 12 - h }
    r.origin.x = max(6, min(r.minX, bounds.maxX - 6 - w))
    r.origin.y = max(6, min(r.minY, bounds.maxY - 6 - h))
    let shape = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowBlurRadius = 8
    shadow.shadowOffset = NSSize(width: 0, height: -2)
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.set()
    NSColor.windowBackgroundColor.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()
    NSColor.separatorColor.setStroke()
    shape.lineWidth = 1
    shape.stroke()
    text.draw(with: r.insetBy(dx: 10, dy: 7), options: [.usesLineFragmentOrigin, .usesFontLeading])
    drawnTooltip = (pick, r)
  }

  private func drawLabels(_ answer: GraphAnswer, lit: Set<String>?, selectedId: String?) {
    let plain = NSFont.systemFont(ofSize: 11), strong = NSFont.systemFont(ofSize: 12, weight: .semibold)
    var requests: [GraphLabels.Request] = []
    var texts: [String: NSAttributedString] = [:]
    for n in answer.nodes {
      guard let c = screen(n.id), bounds.insetBy(dx: -40, dy: -40).contains(c) else { continue }
      let must = n.focus || n.id == hovered || n.id == selectedId
      let dim = lit.map { !$0.contains(n.id) } ?? false
      // While something stands out its labels go first; the others stay where they fit, fainter.
      let text = NSAttributedString(string: labelFor(n), attributes: [
        .font: must ? strong : plain,
        .foregroundColor: dim ? NSColor.tertiaryLabelColor : NSColor.labelColor,
      ])
      texts[n.id] = text
      let size = text.size()
      requests.append(.init(id: n.id, anchor: c, radius: radius(n) + (n.isBridge ? 4 : 0) + (must ? 3 : 0),
                            size: CGSize(width: ceil(size.width) + 2, height: ceil(size.height)), must: must,
                            priority: (n.id == hovered ? 10 : n.id == selectedId ? 9 : 0) + n.weight + (lit != nil && !dim ? 2 : 0),
                            left: layout?.leftLabels.contains(n.id) ?? false, sideOnly: layout?.leftLabels.contains(n.id) ?? false,
                            below: answer.view == "path" && n.focus))
    }
    var titles: [String: CGRect] = [:]
    drawTitles(answer, avoid: &titles)
    let titleRects = Dictionary(uniqueKeysWithValues: drawnTitles.map { ("title:\($0.key)", $0.value) })
    var placed = GraphLabels.place(requests, in: bounds.insetBy(dx: 3, dy: 3), existing: titleRects)
    // Second chance, shorter: those still without a label, around the ones placed.
    var second: [GraphLabels.Request] = []
    for q in requests where placed[q.id] == nil {
      guard let n = answer.node(q.id), let short = shortLabelFor(n), let full = texts[q.id] else { continue }
      let t = NSAttributedString(string: short, attributes: full.attributes(at: 0, effectiveRange: nil))
      texts[q.id] = t
      var r = q
      r.size = CGSize(width: ceil(t.size().width) + 2, height: q.size.height)
      r.sideOnly = false
      second.append(r)
    }
    if !second.isEmpty {
      let others = requests.filter { placed[$0.id] != nil }.map { (id: $0.id, c: $0.anchor, r: $0.radius) }
      placed = GraphLabels.place(second, in: bounds.insetBy(dx: 3, dy: 3), existing: placed, dots: others)
    }
    for id in titleRects.keys { placed[id] = nil }
    for (id, r) in placed {
      guard let t = texts[id] else { continue }
      // A halo in the background colour: a label stays readable over the lines it crosses.
      let halo = NSMutableAttributedString(attributedString: t)
      halo.addAttributes([.strokeColor: Self.background, .strokeWidth: 5, .foregroundColor: Self.background], range: NSRange(location: 0, length: halo.length))
      halo.draw(at: CGPoint(x: r.minX + 1, y: r.minY))
      t.draw(at: CGPoint(x: r.minX + 1, y: r.minY))
    }
    drawnLabels = placed
  }
}

/// The canvas in SwiftUI.
struct GraphCanvas: NSViewRepresentable {
  let answer: GraphAnswer
  let layout: GraphLayout
  var selection: GraphPick?
  var highlightGroup: Int?
  var insets: EdgeInsets
  /// What the details panel covers while something is picked.
  var cover: GraphCover?
  let control: GraphCanvasControl
  let pick: (GraphPick?) -> Void
  let open: (GraphNode) -> Void
  /// Circles: how many people are on screen.
  var shown: (Int) -> Void = { _ in }

  func makeNSView(context: Context) -> GraphCanvasView {
    let v = GraphCanvasView(frame: .zero)
    v.labelFor = GraphText.label
    v.shortLabelFor = GraphText.shortLabel
    control.view = v
    return v
  }

  func updateNSView(_ v: GraphCanvasView, context: Context) {
    control.view = v
    v.onPick = pick
    v.onOpen = open
    v.onShown = shown
    let a = answer
    v.tooltipFor = { GraphText.tooltip($0, in: a) }
    v.titleFor = { GraphText.circleTitle($0) }
    v.insets = NSEdgeInsets(top: insets.top, left: insets.leading, bottom: insets.bottom, right: insets.trailing)
    if v.answer != answer { v.answer = answer }
    if v.layout != layout { v.layout = layout }
    v.cover = cover
    v.selection = selection
    v.highlightGroup = highlightGroup
  }
}
