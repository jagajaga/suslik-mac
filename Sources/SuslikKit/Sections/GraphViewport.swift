import Foundation

/// What a click or a tap picked on a graph.
public enum GraphPick: Hashable, Sendable {
  case node(String)
  case edge(String)
  /// A circle (its title or its region): where it comes from and who is in it.
  case group(Int)
}

/// Where the details panel covers the canvas while something is picked: its right side (that wide) or its bottom
/// (that tall).
public enum GraphCover: Equatable, Sendable {
  case trailing(CGFloat)
  case bottom(CGFloat)
}

/// Room the floating panels take at each edge of the canvas: the fitted graph stays clear of them.
public struct GraphInsets: Equatable, Sendable {
  public var top: CGFloat, left: CGFloat, bottom: CGFloat, right: CGFloat
  public init(top: CGFloat = 16, left: CGFloat = 16, bottom: CGFloat = 16, right: CGFloat = 16) {
    self.top = top; self.left = left; self.bottom = bottom; self.right = right
  }
}

/// How far from a dot or a line a press still hits it: a mouse's few points, a finger's more.
public struct GraphSlack: Equatable, Sendable {
  /// Beyond a dot's radius.
  public var dot: CGFloat
  /// From a line's middle.
  public var line: CGFloat
  public init(dot: CGFloat, line: CGFloat) { self.dot = dot; self.line = line }
  /// The Mac's pointer.
  public static let pointer = GraphSlack(dot: 4, line: 5)
  /// A fingertip (Apple's 44 pt target: a small dot is still easy to hit, the nearest dot wins).
  public static let finger = GraphSlack(dot: 14, line: 10)
}

/// The canvas's text styles: a name, a name that stands out, a circle's title, a line's caption, the hover card's.
public enum GraphFont: Hashable, Sendable {
  case label, strong, title, caption
}

/// Text measured the way the canvas draws it (the apps pass CoreText's measure; tests a fixed one). Called off the
/// main thread: it must be safe there.
public struct GraphMeasure: Sendable {
  /// One line's size in [font].
  public var size: @Sendable (String, GraphFont) -> CGSize
  /// The hover card's text (its first line its title), wrapped at [width].
  public var block: @Sendable ([String], CGFloat) -> CGSize
  public init(size: @escaping @Sendable (String, GraphFont) -> CGSize, block: @escaping @Sendable ([String], CGFloat) -> CGSize) {
    self.size = size; self.block = block
  }

  /// A plain estimate (6.2 pt a character, 14 pt a line): tests, and a canvas before the app's measure is set.
  public static let estimate = GraphMeasure(
    size: { s, f in
      let em: CGFloat = f == .label || f == .caption ? 6.2 : 6.9
      return CGSize(width: CGFloat(s.count) * em, height: f == .label || f == .caption ? 14 : 15)
    },
    block: { lines, w in
      var h: CGFloat = 0, width: CGFloat = 0
      for (i, l) in lines.enumerated() {
        let lw = CGFloat(l.count) * (i == 0 ? 6.9 : 6.2)
        let rows = max(1, (lw / max(1, w)).rounded(.up))
        width = max(width, min(w, lw))
        h += rows * (i == 0 ? 15 : 14) + 1
      }
      return CGSize(width: width, height: h)
    })
}

/// The words the canvas draws for each node and circle, worked out once per answer (the apps' GraphText).
public struct GraphCanvasTexts: Sendable, Equatable {
  public var label: [String: String]
  public var short: [String: String]
  public var title: [Int: String]
  public init(label: [String: String] = [:], short: [String: String] = [:], title: [Int: String] = [:]) {
    self.label = label; self.short = short; self.title = title
  }
}

/// Who is on screen at the zoom and which lines are drawn (the circles' semantic zoom, GraphReveal).
public struct GraphShown: Equatable, Sendable {
  public var visible: Set<String>
  public var lines: Set<String>
  public init(visible: Set<String>, lines: Set<String>) { self.visible = visible; self.lines = lines }
}

/// A graph on a canvas, without the drawing: where the picture sits (its scale and centre), what fits the view, what a
/// point on screen hits, who the circles show at this zoom, and how a zoom or a pick moves the picture. Shared by the
/// Mac (a pointer) and the iPhone (fingers), pure and testable: the screen point a press reports and the point the
/// picture is drawn at are the same numbers, in the canvas's own points, y down.
///
/// The dots keep their size at any zoom (as a map's pins do); only the distances scale. Positions never depend on the
/// zoom (GraphLayout lays everyone out once), so revealing people never moves a dot.
public struct GraphViewport: Sendable {
  public private(set) var answer: GraphAnswer?
  public private(set) var layout: GraphLayout?
  /// Where each node is, in layout units (a dot dragged on the Mac stays where it is put).
  public private(set) var points: [String: CGPoint] = [:]
  /// The canvas's size, in points.
  public private(set) var size: CGSize = .zero
  public private(set) var insets = GraphInsets()
  /// What the details panel covers while something is picked: a dot picked under it is moved out from under it.
  public var cover: GraphCover? {
    // The panel came, went or changed its size (the iPhone's card measures itself after it shows): what is picked
    // moves out from under it again.
    didSet {
      guard cover != oldValue, cover != nil, let p = selection else { return }
      if case .group(let g) = p, focusedGroup == g { focus(on: g, animated: true) } else { keepPickedInSight() }
    }
  }
  public private(set) var selection: GraphPick?
  /// Circles: the circle zoomed to (its people all shown and named); kept while one of them is picked.
  public private(set) var focusedGroup: Int?
  public private(set) var scale: CGFloat = 1
  /// The scale of the fitted picture: the circles' zoom is relative to it (1 = fitted).
  public private(set) var fitScale: CGFloat = 1
  /// Column layouts (meetings) fit their width and their height each.
  public private(set) var aspect: CGFloat = 1
  /// Where the layout's origin is drawn, in the canvas.
  public private(set) var centre: CGPoint = .zero
  /// He moved the picture himself: a resize keeps what he looks at instead of fitting again.
  public private(set) var userMoved = false
  /// A glide under way (a zoom button, a circle picked): advanced by `step(at:)`.
  public private(set) var glide: Glide?
  /// Moves glide only when this is on (off in tests and offscreen pictures, and before the canvas is on screen).
  public var animates = false
  public var slack: GraphSlack = .pointer
  /// The circles fitted to the people shown at that zoom, not to everyone's places (the iPhone: a small screen where
  /// the whole layout's frame left the few shown small in its middle). The Mac fits everyone's places.
  public var fitsShown = false
  public var measure: GraphMeasure = .estimate
  public private(set) var texts = GraphCanvasTexts()
  /// Who the circles show now (nil outside the circles: everyone and every tie).
  public private(set) var shown: GraphShown?

  private(set) var byId: [String: GraphNode] = [:]
  private(set) var edgeById: [String: GraphEdge] = [:]
  /// The answer's reveal order and each id's place in it.
  public private(set) var order: [String] = []
  private(set) var orderIndex: [String: Int] = [:]
  private var revealAt: [String: Double] = [:]
  private var revealBase = 0
  private var shownKey = ""

  public init() {}

  /// A glide from one picture to another (a third of a second, easing out).
  public struct Glide: Sendable, Equatable {
    public var s0: CGFloat, c0: CGPoint, target: CGFloat, c: CGPoint, start: Date
    public static let duration: TimeInterval = 0.32
  }

  // MARK: what is drawn

  /// Sets the answer, its layout and their words. The same people (a rename, a fresh copy of the same answer): what he
  /// looks at stays where it is. Returns whether it is a new picture (the hover and the pointer's state go).
  @discardableResult
  public mutating func set(answer a: GraphAnswer?, layout l: GraphLayout?, texts t: GraphCanvasTexts? = nil) -> Bool {
    if let t { texts = t }
    let answerChanged = a != answer
    let layoutChanged = l != layout
    var fresh = false
    if answerChanged {
      let same = a != nil && answer != nil && a?.view == answer?.view && a?.nodes.map(\.id) == answer?.nodes.map(\.id)
      answer = a
      byId = Dictionary((a?.nodes ?? []).map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
      edgeById = Dictionary((a?.edges ?? []).map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
      order = a?.revealOrder ?? []
      orderIndex = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { x, _ in x })
      revealAt = [:]; revealBase = 0
      if !same { focusedGroup = nil; userMoved = false; fresh = true }
      prepareReveal()
    }
    if layoutChanged {
      layout = l
      points = l?.points ?? [:]
      userMoved = false
    }
    if layoutChanged || fresh { fit(animated: false) }
    refreshShown()
    return fresh
  }

  /// The node with [id] in the answer drawn.
  public func node(_ id: String) -> GraphNode? { byId[id] }
  public func edge(_ id: String) -> GraphEdge? { edgeById[id] }
  public func label(_ n: GraphNode) -> String { texts.label[n.id] ?? n.label }

  // MARK: size and room

  /// The canvas got a new size: a circle picked before it had one is framed now; a picture he moved keeps what he
  /// looks at in the middle; otherwise it is fitted again.
  public mutating func resize(to new: CGSize) {
    guard new != size else { return }
    let old = size
    size = new
    if let g = focusedGroup, old.width < 50 || old.height < 50 {
      // The whole picture's scale first: the circle's zoom is relative to it.
      if let f = fitted() { fitScale = f.scale; prepareReveal() }
      focus(on: g, animated: false)
    } else if userMoved {
      centre.x += (new.width - old.width) / 2
      centre.y += (new.height - old.height) / 2
      if let f = fitted() { fitScale = f.scale }
      prepareReveal()
    } else {
      fit(animated: false)
    }
    refreshShown()
  }

  public mutating func setInsets(_ i: GraphInsets) {
    guard i != insets else { return }
    insets = i
    if !userMoved { fit(animated: false) }
  }

  public var bounds: CGRect { CGRect(origin: .zero, size: size) }

  /// The visible area the graph is fitted into.
  public var room: CGRect {
    CGRect(x: insets.left, y: insets.top, width: max(40, size.width - insets.left - insets.right), height: max(40, size.height - insets.top - insets.bottom))
  }

  /// The fitted picture: its scale, its x stretch (columns), and where the layout's origin goes.
  func fitted() -> (scale: CGFloat, aspect: CGFloat, centre: CGPoint)? {
    guard let layout, !points.isEmpty, size.width > 0 else { return nil }
    // Circles' regions count (their titles sit on top of them).
    var box = layout.discs.isEmpty ? GraphLayout.box(points.values) : layout.bounds.union(GraphLayout.box(points.values))
    var air: CGFloat = 26
    if fitsShown, let ps = shownAtFit(), !ps.isEmpty {
      box = GraphLayout.box(ps)
      // A circle's title over the top row and a name under the bottom one.
      air = 44
    }
    // Room for the dots and the labels beside the outermost ones: a column's labels (meetings) as wide as they are,
    // elsewhere a typical label's width (they can go either side), and a line's height above and below.
    let (left, right) = labelRoom(box)
    let r = CGRect(x: room.minX + left, y: room.minY + air, width: max(40, room.width - left - right), height: max(40, room.height - 2 * air))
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

  /// Where the people the circles show at the fitted zoom are (nil: not circles).
  private func shownAtFit() -> [CGPoint]? {
    guard let answer, answer.ranked else { return nil }
    let base = GraphReveal.baseCount(room.size)
    let at = revealBase == base && revealAt.count == answer.nodes.count ? revealAt : GraphReveal.revealScales(answer, base: base)
    let forced = Set(answer.nodes.filter(\.focus).map(\.id))
    return GraphReveal.visible(at, zoom: 1, forced: forced).compactMap { points[$0] }
  }

  /// The room the labels of the leftmost and rightmost dots need beside them.
  private func labelRoom(_ box: CGRect) -> (CGFloat, CGFloat) {
    guard let answer, let layout, !layout.leftLabels.isEmpty else { return (70, 70) }
    var left: CGFloat = 30, right: CGFloat = 30
    for n in answer.nodes {
      guard let p = points[n.id] else { continue }
      let w = ceil(measure.size(label(n), .label).width) + GraphLayout.radius(n) + 10
      if layout.leftLabels.contains(n.id) { if p.x - box.minX < 1 { left = max(left, w) } } else if box.maxX - p.x < 1 { right = max(right, w) }
    }
    // In a narrow view the labels give way first (the dots' rows stay apart): at most 45% of the width for them.
    let most = room.width * 0.45
    return left + right > most ? (left / (left + right) * most, right / (left + right) * most) : (left, right)
  }

  // MARK: moving

  public mutating func fit(animated: Bool) {
    guard let f = fitted() else { return }
    fitScale = f.scale
    prepareReveal()
    aspect = f.aspect
    move(to: f.scale, centre: f.centre, animated: animated)
    userMoved = false
  }

  /// Goes to [target] scale with the layout's origin at [c]: at once, or gliding there.
  mutating func move(to target: CGFloat, centre c: CGPoint, animated: Bool) {
    glide = nil
    guard animated, animates, abs(target - scale) > 0.001 || hypot(c.x - centre.x, c.y - centre.y) > 0.5 else {
      scale = target; centre = c
      refreshShown()
      return
    }
    glide = Glide(s0: scale, c0: centre, target: target, c: c, start: Date())
  }

  /// Advances the glide to [now]; returns whether one is still under way.
  @discardableResult
  public mutating func step(at now: Date = Date()) -> Bool {
    guard let p = glide else { return false }
    let f = min(1, CGFloat(now.timeIntervalSince(p.start) / Glide.duration))
    let e = 1 - pow(1 - f, 3)
    // Scale geometrically (zooming feels even), the centre along with it.
    scale = p.s0 * pow(p.target / p.s0, e)
    centre = CGPoint(x: p.c0.x + (p.c.x - p.c0.x) * e, y: p.c0.y + (p.c.y - p.c0.y) * e)
    if f >= 1 { glide = nil }
    refreshShown()
    return glide != nil
  }

  /// Zooms by [factor] keeping the layout point under [p] where it is (the view's middle when nil). The circles never
  /// go below the whole picture (zooming out hides people down to the fitted few).
  public mutating func zoom(by factor: CGFloat, around p: CGPoint? = nil, animated: Bool = false) {
    guard factor.isFinite, factor > 0 else { return }
    let at = p ?? CGPoint(x: room.midX, y: room.midY)
    let lowest: CGFloat = answer?.ranked == true ? fitScale : 0.1
    let next = max(lowest, min(6, scale * factor))
    let k = next / scale
    let c = CGPoint(x: at.x - (at.x - centre.x) * k, y: at.y - (at.y - centre.y) * k)
    userMoved = true
    move(to: next, centre: c, animated: animated)
  }

  /// Circles: the zoom relative to the fitted picture (1 = fitted).
  public var zoomLevel: CGFloat { fitScale > 0 ? scale / fitScale : 1 }

  /// Circles: zooms to [level] × the fitted scale around the view's middle, or around [p].
  public mutating func zoom(toLevel level: CGFloat, around p: CGPoint? = nil, animated: Bool = false) {
    zoom(by: level * fitScale / scale, around: p, animated: animated)
  }

  /// Circles: [level] × the fitted scale with layout point [p] in the middle of the view (pictures).
  public mutating func look(at p: CGPoint, level: CGFloat) {
    let s = max(fitScale, min(6, level * fitScale))
    aspect = 1
    userMoved = true
    move(to: s, centre: CGPoint(x: room.midX - p.x * s, y: room.midY - p.y * s), animated: false)
  }

  /// A double-click (or a double tap) on empty space: 1 → 2.2 → 4 → the whole picture.
  public mutating func zoomStep(around p: CGPoint) {
    let z = zoomLevel
    if z >= 3.5 { fit(animated: true); return }
    zoom(toLevel: z < 1.8 ? 2.2 : 4, around: p, animated: true)
  }

  /// Moves the picture by [d] points (a drag, a two-finger scroll).
  public mutating func pan(by d: CGSize) {
    guard d.width.isFinite, d.height.isFinite else { return }
    glide = nil
    centre.x += d.width
    centre.y += d.height
    userMoved = true
  }

  /// A dot dragged to layout point [p] stays there.
  public mutating func place(_ id: String, at p: CGPoint) { if points[id] != nil { points[id] = p } }
  public func point(_ id: String) -> CGPoint? { points[id] }

  /// Zooms to fit circle [g]'s own people (all of them shown and named), clear of the details panel.
  public mutating func focus(on g: Int, animated: Bool) {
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
    case .trailing(let w)?: free.size.width = max(120, size.width - w - free.minX - 8)
    case .bottom(let h)?: free.size.height = max(120, size.height - h - free.minY - 8)
    case nil: break
    }
    // Room for names beside the outermost dots, and a line above and below.
    let mx: CGFloat = min(86, free.width * 0.22), my: CGFloat = 44
    let sx = box.width > 1 ? (free.width - 2 * mx) / box.width : 6
    let sy = box.height > 1 ? (free.height - 2 * my) / box.height : 6
    let target = min(6, max(fitScale, min(sx, sy)))
    aspect = 1
    let c = CGPoint(x: free.midX - box.midX * target, y: free.midY - box.midY * target)
    userMoved = true
    move(to: target, centre: c, animated: animated)
  }

  /// Picks [p] (nil clears). The circles: a circle picked zooms to its people; cleared, back to the whole picture.
  /// Elsewhere a pick under the details panel moves out from under it.
  public mutating func select(_ p: GraphPick?) {
    guard p != selection else { return }
    selection = p
    defer { refreshShown() }
    if answer?.ranked == true {
      switch p {
      case .group(let g)?:
        focusedGroup = g
        focus(on: g, animated: true)
        return
      case nil where focusedGroup != nil:
        focusedGroup = nil
        fit(animated: true)
        return
      default: break
      }
    }
    keepPickedInSight()
  }

  private mutating func keepPickedInSight() {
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
      let limit = size.width - w - 16
      guard p.x > limit, limit > 40 else { return }
      centre.x -= p.x - limit
    case .bottom(let h):
      let limit = size.height - h - 16
      guard p.y > limit, limit > 40 else { return }
      centre.y -= p.y - limit
    }
    userMoved = true
  }

  // MARK: semantic zoom (circles)

  private mutating func prepareReveal() {
    guard let answer, answer.ranked else { revealAt = [:]; revealBase = 0; return }
    let base = GraphReveal.baseCount(room.size)
    guard base != revealBase || revealAt.count != answer.nodes.count else { return }
    revealBase = base
    revealAt = GraphReveal.revealScales(answer, base: base)
    shownKey = ""
  }

  /// The picked node, when it is one of the answer's.
  public var selectedNode: String? { if case .node(let id)? = selection, byId[id] != nil { id } else { nil } }

  /// Works out who the circles show at this zoom (kept until the zoom, the pick or the focus changes).
  private mutating func refreshShown() {
    guard let answer, answer.ranked else { shown = nil; shownKey = ""; return }
    if revealAt.count != answer.nodes.count { prepareReveal() }
    let z = Double(max(1, zoomLevel))
    let sel = selectedNode
    let key = "\(z)|\(sel ?? "")|\(focusedGroup.map(String.init) ?? "")|\(revealBase)"
    guard key != shownKey || shown == nil else { return }
    var forced = Set(answer.nodes.filter(\.focus).map(\.id))
    if let g = focusedGroup { forced.formUnion(answer.members(of: g)) }
    if let s = sel { forced.insert(s); forced.formUnion(answer.neighbours(of: s)) }
    let v = GraphReveal.visible(revealAt, zoom: z, forced: forced)
    let l = GraphReveal.lines(answer, visible: v, zoom: z, selected: sel)
    shown = GraphShown(visible: v, lines: l)
    shownKey = key
  }

  /// Whether a node is on screen (every node outside the circles).
  public func isShown(_ id: String) -> Bool { shown?.visible.contains(id) ?? true }

  // MARK: screen and layout points

  /// A node's centre on the canvas.
  public func screen(_ id: String) -> CGPoint? { points[id].map(screen) }
  /// Layout point [p] on the canvas.
  public func screen(_ p: CGPoint) -> CGPoint { CGPoint(x: centre.x + p.x * scale * aspect, y: centre.y + p.y * scale) }
  /// The layout point drawn at canvas point [q] (the inverse of `screen`).
  public func layoutPoint(_ q: CGPoint) -> CGPoint {
    CGPoint(x: (q.x - centre.x) / (scale * aspect), y: (q.y - centre.y) / scale)
  }

  /// Dots shrink a little when the graph is fitted into a small view, never below 70%.
  public var dotScale: CGFloat { max(0.7, min(1, scale * 1.4)) }
  public func radius(_ n: GraphNode) -> CGFloat { GraphLayout.radius(n) * dotScale }

  // MARK: hit-testing

  /// The dot under [p]: the nearest whose radius (and the slack) reaches it; only dots on screen.
  public func node(at p: CGPoint) -> GraphNode? {
    guard let answer else { return nil }
    let vis = shown?.visible
    var best: (GraphNode, CGFloat)?
    for n in answer.nodes {
      guard vis?.contains(n.id) ?? true, let c = screen(n.id) else { continue }
      let d = hypot(c.x - p.x, c.y - p.y)
      if d <= radius(n) + slack.dot, d < (best?.1 ?? .infinity) { best = (n, d) }
    }
    return best?.0
  }

  /// The tie under [p]: within the slack of its line, away from its ends' dots; only lines drawn.
  public func edge(at p: CGPoint) -> GraphEdge? {
    guard let answer else { return nil }
    let drawn = shown?.lines
    var best: (GraphEdge, CGFloat)?
    for e in answer.edges {
      guard drawn?.contains(e.id) ?? true, let a = screen(e.source), let b = screen(e.target) else { continue }
      let d = Self.distance(p, a, b)
      if d <= slack.line, d < (best?.1 ?? .infinity) { best = (e, d) }
    }
    return best?.0
  }

  /// The circle under [p]: its title ([titles]: where they are drawn now), or its region where no dot or tie is; of
  /// overlapping regions the smallest (the one inside the other).
  public func group(at p: CGPoint, titles: [Int: CGRect] = [:]) -> Int? {
    if let t = titles.sorted(by: { $0.key < $1.key }).first(where: { $0.value.insetBy(dx: -3, dy: -3).contains(p) }) { return t.key }
    guard let layout else { return nil }
    var best: (Int, CGFloat)?
    for (id, d) in layout.discs.sorted(by: { $0.key < $1.key }) {
      let c = screen(d.centre)
      let dist = hypot(c.x - p.x, c.y - p.y)
      if dist <= d.radius * scale, d.radius < (best?.1 ?? .infinity) { best = (id, d.radius) }
    }
    return best?.0
  }

  /// What a press at [p] picks: a dot, else a tie, else a circle.
  public func pick(at p: CGPoint, titles: [Int: CGRect] = [:]) -> GraphPick? {
    if let n = node(at: p) { return .node(n.id) }
    if let e = edge(at: p) { return .edge(e.id) }
    if let g = group(at: p, titles: titles) { return .group(g) }
    return nil
  }

  /// [p]'s distance from the segment a–b, its ends' tenth left out (a press next to a dot is the dot's).
  public static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0.08, min(0.92, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
  }

  // MARK: what stands out

  /// Who is in circle [g] (by membership, as the legend and the hover say).
  public func members(_ g: Int) -> Set<String> {
    Set((answer?.nodes ?? []).filter { $0.meta.circles.contains(g) || $0.meta.circle == g }.map(\.id))
  }
}
