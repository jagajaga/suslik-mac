import Foundation

/// A colour the canvas draws with, named by its role: each app resolves it in its own look (light, dark, the accent).
public indirect enum GraphInk: Hashable, Sendable {
  /// A circle's colour (GraphColors' slot; -1 and out of range: grey).
  case slot(Int)
  case background, label, secondary, tertiary, accent, link, card, separator
  /// [a] mixed with [b], [fraction] of [b] (a faded dot: its colour into the background).
  case mix(GraphInk, GraphInk, Double)
}

/// What one picture of the graph draws, worked out away from the main thread: the circles' regions, the lines, the
/// dots, the circles' titles and the names that fit, and the hover card. Everything is in canvas points at the
/// picture it was built for (`scale`, `aspect`, `centre`); a canvas drawing a newer picture before the next scene is
/// ready moves each piece with its anchor (`map`), so a pinch never waits for the names to be placed again.
public struct GraphScene: Sendable, Equatable {
  public struct Region: Sendable, Equatable {
    public var id: Int
    public var centre: CGPoint
    public var radius: CGFloat
    public var fill: GraphInk
    public var fillAlpha: CGFloat
    /// The rim, when drawn: its alpha and width (its ink is the fill's).
    public var strokeAlpha: CGFloat
    public var strokeWidth: CGFloat
  }

  public struct Line: Sendable, Equatable {
    public var id: String
    public var a: CGPoint, b: CGPoint
    public var width: CGFloat
    public var ink: GraphInk
    public var alpha: CGFloat
    public var dashed: Bool
    public var round: Bool
  }

  public enum Shape: Sendable, Equatable { case disc, square, ring }

  public struct Ring: Sendable, Equatable {
    /// How far outside the dot (negative: inside).
    public var outset: CGFloat
    public var width: CGFloat
    public var ink: GraphInk
    public var alpha: CGFloat
  }

  public struct Dot: Sendable, Equatable {
    public var id: String
    public var centre: CGPoint
    public var radius: CGFloat
    public var shape: Shape
    public var ink: GraphInk
    public var alpha: CGFloat
    /// The thin edge in the background colour that keeps touching dots apart (its alpha; 0: none).
    public var edgeAlpha: CGFloat
    /// "You": a hole in the middle, in the background colour.
    public var hole: Bool
    public var rings: [Ring]
  }

  /// A piece of text: a name beside its dot, a circle's title, a line's caption.
  public struct Text: Sendable, Equatable {
    public var id: String
    public var string: String
    public var font: GraphFont
    /// Where it is drawn: its line's top left, and the box it takes (names: with a little air around them).
    public var origin: CGPoint
    public var rect: CGRect
    /// What it moves with while a newer picture waits for its scene: its dot's centre, its region's top.
    public var anchor: CGPoint
    public var ink: GraphInk
    /// The halo in the background colour behind it (stroke width in percent of the font size, as AppKit's).
    public var halo: CGFloat
    /// A title wider than its box is cut with an ellipsis.
    public var maxWidth: CGFloat?
    public var underline: GraphInk?
  }

  public struct Tip: Sendable, Equatable {
    public var pick: GraphPick
    public var rect: CGRect
    public var lines: [String]
  }

  public var size: CGSize = .zero
  public var scale: CGFloat = 1
  public var aspect: CGFloat = 1
  public var centre: CGPoint = .zero
  public var regions: [Region] = []
  public var lines: [Line] = []
  public var captions: [Text] = []
  public var dots: [Dot] = []
  public var titles: [Text] = []
  public var labels: [Text] = []
  public var tip: Tip?
  /// The accessibility label: the answer's title.
  public var title = ""

  public init() {}

  /// Each named node's box (tests read them: nothing overlaps, nothing leaves the view).
  public var labelRects: [String: CGRect] { Dictionary(labels.map { ($0.id, $0.rect) }, uniquingKeysWith: { a, _ in a }) }
  /// Each circle title's box, by circle.
  public var titleRects: [Int: CGRect] { Dictionary(titles.compactMap { t in Int(t.id).map { ($0, t.rect) } }, uniquingKeysWith: { a, _ in a }) }

  // MARK: a newer picture

  /// Canvas point [q] of this scene in the picture of [v] (the same point of the layout).
  public func map(_ q: CGPoint, to v: GraphViewport) -> CGPoint {
    guard scale > 0, aspect > 0 else { return q }
    let kx = (v.scale * v.aspect) / (scale * aspect), ky = v.scale / scale
    return CGPoint(x: v.centre.x + (q.x - centre.x) * kx, y: v.centre.y + (q.y - centre.y) * ky)
  }

  /// A length of this scene's layout (a region's radius) in the picture of [v].
  public func mapLength(_ r: CGFloat, to v: GraphViewport) -> CGFloat { scale > 0 ? r * v.scale / scale : r }

  /// Whether this scene was built for [v]'s picture (nothing to move).
  public func isCurrent(for v: GraphViewport) -> Bool {
    abs(v.scale - scale) < 0.0001 && abs(v.aspect - aspect) < 0.0001 && abs(v.centre.x - centre.x) < 0.01 && abs(v.centre.y - centre.y) < 0.01 && v.size == size
  }

  /// A text's box in the picture of [v]: moved with its anchor.
  public func rect(_ t: Text, in v: GraphViewport) -> CGRect {
    let a = map(t.anchor, to: v)
    return t.rect.offsetBy(dx: a.x - t.anchor.x, dy: a.y - t.anchor.y)
  }

  /// The circles' titles where they are in the picture of [v] (a click on one picks its circle).
  public func titleRects(in v: GraphViewport) -> [Int: CGRect] {
    Dictionary(titles.compactMap { t in Int(t.id).map { ($0, rect(t, in: v)) } }, uniquingKeysWith: { a, _ in a })
  }
}

/// What the pointer is over and what stands out besides the pick: the input of a scene with the viewport.
public struct GraphHover: Equatable, Sendable {
  public var node: String?
  public var edge: String?
  public var group: Int?
  /// A legend row under the pointer: its circle (colour slot) stands out.
  public var legendColor: Int?
  /// Where the pointer is (the hover card sits beside it).
  public var pointer: CGPoint?
  /// The hover card's lines (the app's words for what is hovered).
  public var tip: [String] = []
  public init(node: String? = nil, edge: String? = nil, group: Int? = nil, legendColor: Int? = nil, pointer: CGPoint? = nil, tip: [String] = []) {
    self.node = node; self.edge = edge; self.group = group; self.legendColor = legendColor; self.pointer = pointer; self.tip = tip
  }
  public var pick: GraphPick? { node.map { .node($0) } ?? edge.map { .edge($0) } ?? group.map { .group($0) } }
}

extension GraphScene {
  /// The scene for [v] with [hover] over it, in a dark look or not. Pure: the same input draws the same picture, on any
  /// thread.
  public static func build(_ v: GraphViewport, hover: GraphHover = GraphHover(), dark: Bool = false) -> GraphScene {
    var s = GraphScene()
    s.size = v.size; s.scale = v.scale; s.aspect = v.aspect; s.centre = v.centre
    guard let answer = v.answer, !v.points.isEmpty, v.size.width > 0, v.size.height > 0 else { return s }
    s.title = answer.title
    if answer.ranked { s.buildRanked(v, answer, hover: hover, dark: dark) } else { s.buildPlain(v, answer, hover: hover) }
    s.tip = tip(v, hover: hover)
    return s
  }

  // MARK: the other views (a person's network, how you know someone, meetings)

  /// The ids that stand out (the hovered or selected dot and its ties, a legend row's circle); nil: all do.
  static func lit(_ v: GraphViewport, _ answer: GraphAnswer, hover: GraphHover) -> Set<String>? {
    if let g = hover.legendColor { return answer.contexts ? v.members(g) : Set(answer.nodes.filter { $0.group == g || $0.meta.circle == g }.map(\.id)) }
    if let h = hover.node { return answer.neighbours(of: h).union([h]) }
    if let eid = hover.edge, let e = v.edge(eid) { return [e.source, e.target] }
    if let g = hover.group { return v.members(g) }
    switch v.selection {
    case .node(let id)? where v.node(id) != nil: return answer.neighbours(of: id).union([id])
    case .edge(let eid)?: return v.edge(eid).map { [$0.source, $0.target] }
    case .group(let g)?: return v.members(g)
    default: return nil
    }
  }

  /// A tie's thickness: by its weight, and thinner when it is only a mention.
  public static func lineWidth(_ e: GraphEdge, picked: Bool) -> CGFloat {
    e.strong ? (picked ? 2 : 1) + 2.6 * e.weight : (picked ? 1.6 : 0.9)
  }

  /// A tie's opacity when nothing is picked (or it is not part of what is): the strong ones clearly there.
  public static func lineAlpha(_ e: GraphEdge, lit: Bool, density: Double) -> CGFloat {
    if lit { return e.strong ? 0.08 : 0.04 }
    return CGFloat(e.strong ? (0.28 + 0.4 * e.weight) * max(0.6, density) : 0.16 * density)
  }

  private mutating func buildPlain(_ v: GraphViewport, _ answer: GraphAnswer, hover: GraphHover) {
    let lit = Self.lit(v, answer, hover: hover)
    let selectedGroup: Int? = if case .group(let g)? = v.selection { g } else { nil }

    // The circles' regions (contexts): a faint wash of the circle's colour with a rim.
    if let layout = v.layout {
      for (id, d) in layout.discs.sorted(by: { $0.key < $1.key }) {
        guard let g = answer.groups.first(where: { ($0.circle ?? $0.id) == id }) else { continue }
        let on = selectedGroup == id || hover.group == id || hover.legendColor == g.color
        let quiet = lit != nil && !on
        regions.append(Region(id: id, centre: v.screen(d.centre), radius: d.radius * v.scale, fill: .slot(g.color),
                              fillAlpha: quiet ? 0.03 : on ? 0.16 : 0.08, strokeAlpha: quiet ? 0.15 : on ? 0.9 : 0.4, strokeWidth: on ? 2 : 1))
      }
    }

    // Ties: as thick as they are strong. Talking is a solid line; being only named together a thin dashed one. The
    // weak first, so the strong are drawn over them; many ties each a little fainter.
    let density = min(1, sqrt(80 / Double(max(80, answer.edges.count))))
    for e in answer.edges.sorted(by: { ($0.strong ? 1 : 0, $0.weight) < ($1.strong ? 1 : 0, $1.weight) }) {
      guard let a = v.screen(e.source), let b = v.screen(e.target), let s = v.node(e.source), let t = v.node(e.target) else { continue }
      let on = lit.map { $0.contains(e.source) && $0.contains(e.target) } ?? false
      let picked = v.selection == .edge(e.id) || hover.edge == e.id
      let faint = s.isIndirect || t.isIndirect
      let ink: GraphInk, alpha: CGFloat
      if picked {
        ink = .accent; alpha = 1
      } else if on {
        ink = .slot(s.kind == .meeting || s.kind == .you ? t.group : s.group); alpha = e.strong ? 0.85 : 0.5
      } else {
        ink = .label; alpha = Self.lineAlpha(e, lit: lit != nil, density: density) * (faint ? 0.6 : 1)
      }
      lines.append(Line(id: e.id, a: a, b: b, width: Self.lineWidth(e, picked: picked), ink: ink, alpha: alpha, dashed: !e.strong, round: false))
      // Him and them tied only by being named together: the line says so.
      if answer.view == "path", !e.strong, s.focus, t.focus {
        let text = String(localized: "only named together")
        let size = v.measure.size(text, .caption)
        let mid = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)
        if hypot(b.x - a.x, b.y - a.y) > size.width + 80 {
          let o = CGPoint(x: mid.x - size.width / 2, y: mid.y - size.height - 4)
          captions.append(Text(id: "caption:" + e.id, string: text, font: .caption, origin: o, rect: CGRect(origin: o, size: size), anchor: mid,
                               ink: .secondary, halo: 0, maxWidth: nil, underline: nil))
        }
      }
    }

    // Dots, the small ones first.
    let selectedId = v.selectedNode
    for n in answer.nodes.sorted(by: { ($0.focus ? 1 : 0, $0.weight) < ($1.focus ? 1 : 0, $1.weight) }) {
      guard let c = v.screen(n.id) else { continue }
      let dim = lit.map { !$0.contains(n.id) } ?? false
      let alpha: CGFloat = (dim ? 0.35 : 1) * (n.isIndirect ? 0.5 : 1)
      var rings: [Ring] = []
      if n.isBridge { rings.append(Ring(outset: 3.5, width: 1.5, ink: .slot(n.group), alpha: alpha)) }
      if n.id == selectedId || n.focus {
        rings.append(Ring(outset: n.isBridge ? 6.5 : 4, width: n.id == selectedId ? 2.5 : 1.5, ink: n.id == selectedId ? .accent : .label,
                          alpha: n.id == selectedId ? 1 : 0.55 * alpha))
      }
      let shape: Shape = n.kind == .topic ? .ring : n.kind == .place || n.kind == .meeting ? .square : .disc
      dots.append(Dot(id: n.id, centre: c, radius: v.radius(n), shape: shape, ink: .slot(n.group), alpha: alpha,
                      edgeAlpha: n.kind == .topic ? 0 : alpha, hole: n.kind == .you, rings: rings))
    }

    // Names: the subjects', the hovered and the picked first, then by weight; then the circles' titles over their
    // regions, and the names that did not fit, shorter, around the ones placed.
    struct Want { var request: GraphLabels.Request; var text: String; var strong: Bool; var dim: Bool }
    var wants: [Want] = []
    for n in answer.nodes {
      guard let c = v.screen(n.id), v.bounds.insetBy(dx: -40, dy: -40).contains(c) else { continue }
      let must = n.focus || n.id == hover.node || n.id == selectedId
      let dim = lit.map { !$0.contains(n.id) } ?? false
      let text = v.label(n)
      let size = v.measure.size(text, must ? .strong : .label)
      let left = v.layout?.leftLabels.contains(n.id) ?? false
      wants.append(Want(request: .init(id: n.id, anchor: c, radius: v.radius(n) + (n.isBridge ? 4 : 0) + (must ? 3 : 0),
                                       size: CGSize(width: ceil(size.width) + 2, height: ceil(size.height)), must: must,
                                       priority: (n.id == hover.node ? 10 : n.id == selectedId ? 9 : 0) + n.weight + (lit != nil && !dim ? 2 : 0),
                                       left: left, sideOnly: left, below: answer.view == "path" && n.focus),
                        text: text, strong: must, dim: dim))
    }
    placeTitles(v, answer, hover: hover, visible: nil)
    let titleRects = Dictionary(titles.map { ("title:" + $0.id, $0.rect) }, uniquingKeysWith: { a, _ in a })
    let area = v.bounds.insetBy(dx: 3, dy: 3)
    var placed = GraphLabels.place(wants.map(\.request), in: area, existing: titleRects)
    var texts = Dictionary(wants.map { ($0.request.id, $0.text) }, uniquingKeysWith: { a, _ in a })
    // Second chance, shorter: those still without a label, around the ones placed.
    var second: [GraphLabels.Request] = []
    for w in wants where placed[w.request.id] == nil {
      guard let short = v.texts.short[w.request.id] else { continue }
      texts[w.request.id] = short
      var r = w.request
      r.size = CGSize(width: ceil(v.measure.size(short, w.strong ? .strong : .label).width) + 2, height: r.size.height)
      r.sideOnly = false
      second.append(r)
    }
    if !second.isEmpty {
      let others = wants.filter { placed[$0.request.id] != nil }.map { (id: $0.request.id, c: $0.request.anchor, r: $0.request.radius) }
      placed = GraphLabels.place(second, in: area, existing: placed, dots: others)
    }
    for id in titleRects.keys { placed[id] = nil }
    for w in wants {
      guard let r = placed[w.request.id], let t = texts[w.request.id] else { continue }
      // A halo in the background colour: a label stays readable over the lines it crosses.
      labels.append(Text(id: w.request.id, string: t, font: w.strong ? .strong : .label, origin: CGPoint(x: r.minX + 1, y: r.minY), rect: r,
                         anchor: w.request.anchor, ink: w.dim ? .tertiary : .label, halo: 5, maxWidth: nil, underline: nil))
    }
  }

  // MARK: the circles (ranked)

  /// A tie's width, opacity and colour in the circles (spec §5 "How the apps draw it"): as thick and as dark as it is
  /// strong; a bridge in the link colour; the picked person's in the accent colour; dimmed ones barely there.
  public static func rankedLine(_ e: GraphEdge, touched: Bool, dim: Bool, dark: Bool) -> (width: CGFloat, alpha: CGFloat, ink: GraphInk) {
    let w = CGFloat(e.weight)
    if touched { return (1.4 + 1.6 * w, 0.9, .accent) }
    let width = 0.7 + 1.5 * w
    if dim { return (width, 0.07, e.bridge ? .link : .secondary) }
    if e.bridge { return (width, (dark ? 0.5 : 0.42) + 0.2 * w, .link) }
    return (width, (dark ? 0.2 : 0.16) + 0.36 * w, .secondary)
  }

  /// A circle's region: a flat wash of its colour (no gradient: nothing to band), stronger when it is the one zoomed to.
  public static func regionAlpha(on: Bool, quiet: Bool, dark: Bool) -> CGFloat { quiet ? 0.025 : on ? 0.11 : dark ? 0.075 : 0.06 }

  private mutating func buildRanked(_ v: GraphViewport, _ answer: GraphAnswer, hover: GraphHover, dark: Bool) {
    guard let shown = v.shown else { return }
    let vis = shown.visible
    let sel = v.selectedNode
    let near = sel.map { answer.neighbours(of: $0) } ?? []
    let focus = v.focusedGroup.map { Set(answer.members(of: $0)) }
    let pickedEdge: String? = if case .edge(let id)? = v.selection { id } else { nil }
    func outOfFocus(_ id: String) -> Bool { focus.map { !$0.contains(id) } ?? false }
    func outOfSelection(_ id: String) -> Bool { sel.map { id != $0 && !near.contains(id) } ?? false }
    func dim(_ id: String) -> Bool { outOfSelection(id) || (sel == nil && outOfFocus(id)) }

    // Regions, under everything.
    if let layout = v.layout {
      let legendCircle = hover.legendColor.flatMap { c in answer.groups.first { $0.color == c }?.circleId }
      let hoveredOrFocus = Set([v.focusedGroup, hover.group, legendCircle].compactMap { $0 })
      for (id, d) in layout.discs.sorted(by: { ($0.value.radius, $1.key) > ($1.value.radius, $0.key) }) {
        guard let g = answer.circle(id) else { continue }
        let on = hoveredOrFocus.contains(id)
        let quiet = (v.focusedGroup != nil && v.focusedGroup != id) || (sel != nil && !on)
        // The one under the pointer or zoomed to: a hairline says it is one thing to click.
        let rim = hover.group == id || v.focusedGroup == id
        regions.append(Region(id: id, centre: v.screen(d.centre), radius: d.radius * v.scale, fill: .slot(g.color),
                              fillAlpha: Self.regionAlpha(on: on, quiet: quiet, dark: dark), strokeAlpha: rim ? 0.35 : 0, strokeWidth: rim ? 1 : 0))
      }
    }

    // Lines: the plain first, then bridges, then the picked and hovered person's on top.
    let hov = hover.node.flatMap { vis.contains($0) ? $0 : nil }
    var todo: [(GraphEdge, Int)] = []
    for e in answer.edges where e.strong && vis.contains(e.source) && vis.contains(e.target) {
      let touched = sel.map(e.touches) ?? false
      let hoverTie = hov.map(e.touches) ?? false
      guard shown.lines.contains(e.id) || hoverTie || e.id == pickedEdge else { continue }
      todo.append((e, e.id == pickedEdge || touched || hoverTie ? 2 : e.bridge ? 1 : 0))
    }
    for (e, layer) in todo.sorted(by: { ($0.1, $0.0.weight, $0.0.id) < ($1.1, $1.0.weight, $1.0.id) }) {
      guard let a = v.screen(e.source), let b = v.screen(e.target) else { continue }
      let touched = layer == 2
      let inFocus = focus.map { $0.contains(e.source) && $0.contains(e.target) } ?? true
      let style = Self.rankedLine(e, touched: touched, dim: !touched && (sel != nil || !inFocus), dark: dark)
      lines.append(Line(id: e.id, a: a, b: b, width: style.width + (e.id == pickedEdge || e.id == hover.edge ? 1 : 0), ink: style.ink,
                        alpha: style.alpha, dashed: false, round: true))
    }

    // Dots, the small ones first; dimmed ones mixed into the background (opaque: no line shows through a dot).
    for n in answer.nodes.filter({ vis.contains($0.id) }).sorted(by: { ($0.weight, $0.id) < ($1.weight, $1.id) }) {
      guard let c = v.screen(n.id) else { continue }
      let faded = dim(n.id)
      let ink: GraphInk = faded ? .mix(.slot(n.group), .background, 0.72) : .slot(n.group)
      var rings: [Ring] = []
      if n.isBridge { rings.append(Ring(outset: 3.5, width: 1.5, ink: ink, alpha: 1)) }
      if n.id == sel || n.focus {
        rings.append(Ring(outset: n.isBridge ? 6.5 : 4, width: n.id == sel ? 2.5 : 1.5, ink: n.id == sel ? .accent : .label, alpha: n.id == sel ? 1 : 0.55))
      }
      dots.append(Dot(id: n.id, centre: c, radius: v.radius(n), shape: .disc, ink: ink, alpha: 1, edgeAlpha: 1, hole: false, rings: rings))
    }

    // Titles over their regions, then names: the picked, its neighbours and the zoomed-to circle's people first, then
    // by rank; each where it overlaps no other name, no title and no dot, with a little air around it.
    placeTitles(v, answer, hover: hover, visible: vis)
    let titleRects = Dictionary(titles.map { ("title:" + $0.id, $0.rect) }, uniquingKeysWith: { a, _ in a })
    let air: CGFloat = 3
    var requests: [GraphLabels.Request] = []
    var info: [String: (text: String, strong: Bool, faded: Bool, anchor: CGPoint)] = [:]
    for n in answer.nodes where vis.contains(n.id) {
      guard let c = v.screen(n.id), v.bounds.insetBy(dx: -40, dy: -40).contains(c) else { continue }
      let must = n.focus || n.id == hov || n.id == sel
      let text = v.label(n)
      let size = v.measure.size(text, must ? .strong : .label)
      info[n.id] = (text, must, dim(n.id), c)
      var priority = 1000 - Double(v.orderIndex[n.id] ?? 999)
      if n.id == sel { priority += 30_000 } else if near.contains(n.id) { priority += 20_000 }
      if focus?.contains(n.id) == true { priority += 10_000 }
      requests.append(.init(id: n.id, anchor: c, radius: v.radius(n) + (n.isBridge ? 4 : 0) + (n.id == sel || n.focus ? 4 : 0),
                            size: CGSize(width: ceil(size.width) + 2 + 2 * air, height: ceil(size.height)), must: must, priority: priority))
    }
    // Names stay clear of the details panel over the canvas, and of what floats along its top (the Mac's bar, the
    // iPhone's count): a name under it could not be read.
    var area = v.bounds.insetBy(dx: 3, dy: 3)
    if v.insets.top > area.minY, v.insets.top < area.maxY - 40 { area = CGRect(x: area.minX, y: v.insets.top, width: area.width, height: area.maxY - v.insets.top) }
    switch v.cover {
    case .trailing(let w)? where v.selection != nil: area.size.width = max(40, area.width - w)
    case .bottom(let h)? where v.selection != nil: area.size.height = max(40, area.height - h)
    default: break
    }
    var placed = GraphLabels.place(requests, in: area, gap: 4 - air, existing: titleRects)
    for id in titleRects.keys { placed[id] = nil }
    for q in requests {
      guard let r = placed[q.id], let i = info[q.id] else { continue }
      labels.append(Text(id: q.id, string: i.text, font: i.strong ? .strong : .label, origin: CGPoint(x: r.minX + air + 1, y: r.minY), rect: r,
                         anchor: i.anchor, ink: i.faded ? .tertiary : .label, halo: 5, maxWidth: nil, underline: nil))
    }
  }

  /// The circles' titles: on top of their regions, never on each other (a lower one moves down into its region). The
  /// circles: a title goes above its region only where that is on screen, else inside what is visible of it, near the
  /// top; a region off screen has none (never a title pinned to the view's edge over another circle).
  private mutating func placeTitles(_ v: GraphViewport, _ answer: GraphAnswer, hover: GraphHover, visible: Set<String>?) {
    guard let layout = v.layout, !layout.discs.isEmpty else { return }
    let bounds = v.bounds
    let dots = answer.nodes.filter { visible?.contains($0.id) ?? true }.compactMap { n in v.screen(n.id).map { (c: $0, r: v.radius(n)) } }
    let selectedGroup: Int? = if case .group(let g)? = v.selection { g } else { nil }
    var placed: [CGRect] = []
    for (id, d) in layout.discs.sorted(by: { ($0.value.radius, $1.key) > ($1.value.radius, $0.key) }) {
      guard let g = answer.groups.first(where: { ($0.circle ?? $0.id) == id }) else { continue }
      let c = v.screen(d.centre), r = d.radius * v.scale
      let on = selectedGroup == id || hover.group == id
      let text = v.texts.title[id] ?? g.label
      let size = v.measure.size(text, .title)
      let w = min(ceil(size.width) + 4, max(80, bounds.width - 12)), h = ceil(size.height)
      var rect = CGRect(x: c.x - w / 2, y: c.y - r - h - 3, width: w, height: h)
      rect.origin.x = max(4, min(rect.minX, bounds.maxX - 4 - w))
      // Clear of the other titles and of every dot: up first (off the region), then down into it.
      func free(_ q: CGRect) -> Bool {
        !placed.contains { $0.intersects(q) } && !dots.contains { GraphLabels.circle($0.c, $0.r + 2, hits: q) } && bounds.insetBy(dx: 3, dy: 3).contains(q)
      }
      let start = rect
      var options = ([0, -1, -2, 1, 2, 3, 4, 5, 6, 7, 8] as [CGFloat]).map { start.offsetBy(dx: 0, dy: $0 * (h + 2)) }
      if answer.ranked {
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
      let ink: GraphInk = .mix(.slot(g.color), .label, g.color == 6 ? 0.5 : 0.35)
      titles.append(Text(id: String(id), string: text, font: .title, origin: CGPoint(x: rect.minX + 2, y: rect.minY), rect: rect,
                         anchor: CGPoint(x: c.x, y: c.y - r), ink: ink, halo: 6, maxWidth: rect.width - 4, underline: on ? .slot(g.color) : nil))
      placed.append(rect)
    }
  }

  // MARK: the hover card

  /// The hover card: beside the pointer, inside the view, over everything.
  static func tip(_ v: GraphViewport, hover: GraphHover) -> Tip? {
    guard let pick = hover.pick, !hover.tip.isEmpty, let at = hover.pointer ?? hover.node.flatMap({ v.screen($0) }) else { return nil }
    let lines = Array(hover.tip.prefix(5))
    let maxWidth = min(320, v.size.width - 24)
    let size = v.measure.block(lines, maxWidth)
    let w = ceil(size.width) + 20, h = ceil(size.height) + 14
    var r = CGRect(x: at.x + 14, y: at.y + 16, width: w, height: h)
    if r.maxX > v.size.width - 6 { r.origin.x = at.x - 14 - w }
    if r.maxY > v.size.height - 6 { r.origin.y = at.y - 12 - h }
    r.origin.x = max(6, min(r.minX, v.size.width - 6 - w))
    r.origin.y = max(6, min(r.minY, v.size.height - 6 - h))
    return Tip(pick: pick, rect: r, lines: lines)
  }
}
