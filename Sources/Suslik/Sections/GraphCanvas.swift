import AppKit
import SwiftUI
import SuslikKit

// feature: graphs
/// The colour of a group slot (0...7, -1 grey): the system's own categorical colours, so they follow light and dark
/// and sit with the rest of the Mac. The same slot is the same circle within one answer only.
enum GraphColors {
  static let slots: [NSColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPink, .systemPurple, .systemTeal, .systemYellow, .systemBrown]
  static func ns(_ slot: Int) -> NSColor { slots.indices.contains(slot) ? slots[slot] : .systemGray }
  static func color(_ slot: Int) -> Color { Color(nsColor: ns(slot)) }
}

/// What a click picked on the canvas.
enum GraphPick: Hashable {
  case node(String)
  case edge(String)
  /// A circle (its title or its region): where it comes from and who is in it.
  case group(Int)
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
  func zoomIn() { view?.zoom(by: 1.25) }
  func zoomOut() { view?.zoom(by: 0.8) }
  func fit() { view?.fit(animated: true) }
}

/// A graph answer, drawn: ties as lines, people as dots coloured by circle, places and meetings as squares, topics
/// as rings; the labels that fit. Scroll or drag to move it, pinch (or ⌘-scroll) to zoom, hover to see a dot's ties,
/// click for its details, double-click a person to centre the graph on them. The dots keep their size at any zoom
/// (as a map's pins do); only the distances scale.
final class GraphCanvasView: NSView {
  var answer: GraphAnswer? { didSet { if answer != oldValue { hovered = nil; hoveredEdge = nil; userMoved = false; fit(animated: false) } } }
  var layout: GraphLayout? { didSet { if layout != oldValue { points = layout?.points ?? [:]; userMoved = false; fit(animated: false) } } }
  var selection: GraphPick? { didSet { if selection != oldValue { needsDisplay = true; keepPickedInSight() } } }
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
  private var scale: CGFloat = 1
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
    if userMoved {
      // Keep what he looked at in the middle of the view.
      centre.x += (newSize.width - old.width) / 2
      centre.y += (newSize.height - old.height) / 2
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

  func fit(animated: Bool) {
    guard let layout, !points.isEmpty, bounds.width > 0 else { needsDisplay = true; return }
    // Circles' regions count (their titles sit on top of them).
    let box = layout.discs.isEmpty ? GraphLayout.box(points.values) : layout.bounds.union(GraphLayout.box(points.values))
    // Room for the dots and the labels beside the outermost ones: a column's labels (meetings) as wide as they are,
    // elsewhere a typical label's width (they can go either side), and a line's height above and below.
    let (left, right) = labelRoom(box)
    let r = CGRect(x: room.minX + left, y: room.minY + 26, width: max(40, room.width - left - right), height: max(40, room.height - 52))
    let sx = box.width > 1 ? r.width / box.width : 4
    let sy = box.height > 1 ? r.height / box.height : 4
    if !layout.leftLabels.isEmpty {
      scale = max(0.15, min(sy, 1.6))
      aspect = max(0.3, min(1.5, sx / scale))
    } else {
      scale = max(0.15, min(sx, sy, 1.6))
      aspect = 1
    }
    centre = CGPoint(x: r.midX - box.midX * scale * aspect, y: r.midY - box.midY * scale)
    userMoved = false
    needsDisplay = true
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

  func zoom(by factor: CGFloat, around p: CGPoint? = nil) {
    let at = p ?? CGPoint(x: room.midX, y: room.midY)
    let next = max(0.1, min(6, scale * factor))
    let k = next / scale
    centre = CGPoint(x: at.x - (at.x - centre.x) * k, y: at.y - (at.y - centre.y) * k)
    // (aspect stays: zooming scales both ways alike)
    scale = next
    userMoved = true
    needsDisplay = true
  }

  /// A node's centre in the view.
  func screen(_ id: String) -> CGPoint? { points[id].map(screen) }
  func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: centre.x + p.x * scale * aspect, y: centre.y + p.y * scale) }

  /// Dots shrink a little when the graph is fitted into a small view, never below 70%.
  private var dotScale: CGFloat { max(0.7, min(1, scale * 1.4)) }
  func radius(_ n: GraphNode) -> CGFloat { GraphLayout.radius(n) * dotScale }

  /// The dot under [p] (the nearest, within its radius and a few points of slack).
  func node(at p: CGPoint) -> GraphNode? {
    guard let answer else { return nil }
    var best: (GraphNode, CGFloat)?
    for n in answer.nodes {
      guard let c = screen(n.id) else { continue }
      let d = hypot(c.x - p.x, c.y - p.y)
      if d <= radius(n) + 4, d < (best?.1 ?? .infinity) { best = (n, d) }
    }
    return best?.0
  }

  /// The tie under [p]: within 5 points of its line, away from its ends' dots.
  func edge(at p: CGPoint) -> GraphEdge? {
    guard let answer else { return nil }
    var best: (GraphEdge, CGFloat)?
    for e in answer.edges {
      guard let a = screen(e.source), let b = screen(e.target) else { continue }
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
    var best: (Int, CGFloat)?
    for (id, d) in layout.discs {
      let c = screen(d.centre)
      let dist = hypot(c.x - p.x, c.y - p.y)
      if dist <= d.radius * scale, dist < (best?.1 ?? .infinity) { best = (id, dist) }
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
    case "+", "=": zoom(by: 1.25)
    case "-": zoom(by: 0.8)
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
  private func drawTitles(_ answer: GraphAnswer, avoid: inout [String: CGRect]) {
    guard let layout, !layout.discs.isEmpty else { return }
    let dots = answer.nodes.compactMap { n in screen(n.id).map { (c: $0, r: radius(n)) } }
    let selectedGroup: Int? = if case .group(let g)? = selection { g } else { nil }
    for (id, d) in layout.discs.sorted(by: { $0.value.radius > $1.value.radius }) {
      guard let g = answer.groups.first(where: { ($0.circle ?? $0.id) == id }) else { continue }
      let c = screen(d.centre), r = d.radius * scale
      let on = selectedGroup == id || hoveredGroup == id
      let t = NSAttributedString(string: titleFor(g), attributes: [
        .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
        .foregroundColor: GraphColors.ns(g.color).blended(withFraction: 0.35, of: .labelColor) ?? .labelColor,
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
      for step in [0, -1, -2, 1, 2, 3, 4, 5, 6, 7, 8] as [CGFloat] {
        let r = start.offsetBy(dx: 0, dy: step * (h + 2))
        if free(r) { rect = r; break }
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
