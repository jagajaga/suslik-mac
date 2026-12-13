import SwiftUI
import CoreText
import SuslikKit

// feature: graphs, graphs.circles.zoom, graphs.circles.lines
/// The graph canvas both apps draw (owner, 2026-12: "one shared SwiftUI canvas, so the iPhone gets it too"): a
/// SwiftUI Canvas painting the scene SuslikKit works out (GraphScene) for the picture SuslikKit keeps (GraphViewport).
/// The Mac explores it with the pointer (hover cards, click, drag, scroll, ⌘-scroll and pinch to zoom, double-click);
/// the iPhone with fingers (pinch, pan, tap a person to open them, long-press for actions).
///
/// Nothing is laid out on the main thread while it moves: the layout is worked out once (GraphLayout, off the main
/// thread), and each new picture's scene (who is named where) is built in the background while the canvas draws the
/// last one moved to the new picture.
@MainActor @Observable public final class GraphCanvasModel {
  public private(set) var viewport = GraphViewport()
  public private(set) var scene = GraphScene()
  public private(set) var hovering = GraphHover()
  /// A legend row under the pointer: its circle stands out.
  public private(set) var highlightGroup: Int?
  public private(set) var dark = false

  @ObservationIgnored public var onPick: (GraphPick?) -> Void = { _ in }
  /// A double-click on a person (the Mac), a tap on one (the iPhone).
  @ObservationIgnored public var onOpen: (GraphNode) -> Void = { _ in }
  /// Circles: how many people are on screen now, whenever it changes.
  @ObservationIgnored public var onShown: (Int) -> Void = { _ in }
  /// A long press on the iPhone: what is under the finger (nil: nothing), and where.
  @ObservationIgnored public var onLongPress: (GraphPick?, CGPoint) -> Void = { _, _ in }
  /// The hover card's lines for a dot, a tie or a circle.
  @ObservationIgnored public var tooltipFor: (GraphPick) -> [String] = { _ in [] }
  /// The iPhone: a tap on a person opens them (the Mac: a click picks, a double-click opens).
  @ObservationIgnored public var tapOpens = false

  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var applied = 0
  @ObservationIgnored private var building = false
  @ObservationIgnored private var lastShown = -1
  @ObservationIgnored private var glideTimer: Timer?
  @ObservationIgnored private var dragging: (start: CGPoint, node: String?, moved: Bool, origin: CGPoint)?
  @ObservationIgnored private var touch = GraphTouch()
  @ObservationIgnored private var pinchLast: CGFloat = 1
  @ObservationIgnored private var holdTask: Task<Void, Never>?

  public init(slack: GraphSlack = .pointer, tapOpens: Bool = false, fitsShown: Bool = false) {
    self.tapOpens = tapOpens
    viewport.slack = slack
    viewport.fitsShown = fitsShown
    viewport.measure = GraphTextMeasure.measure
  }

  // MARK: what is drawn

  /// The page's state: the answer and its layout, the room its panels leave, what the details panel covers, what is
  /// picked, the legend row under the pointer. Called whenever the page changes; only what changed moves anything.
  public func apply(answer: GraphAnswer, layout: GraphLayout, insets: GraphInsets, cover: GraphCover?, selection: GraphPick?,
                    highlightGroup: Int?) {
    viewport.setInsets(insets)
    if answer != viewport.answer || layout != viewport.layout {
      let texts = answer == viewport.answer ? nil : Self.texts(answer)
      if viewport.set(answer: answer, layout: layout, texts: texts) { hovering = GraphHover(); dragging = nil }
    }
    viewport.cover = cover
    viewport.select(selection)
    if highlightGroup != self.highlightGroup { self.highlightGroup = highlightGroup; hovering.legendColor = highlightGroup }
    changed()
  }

  static func texts(_ a: GraphAnswer) -> GraphCanvasTexts {
    var t = GraphCanvasTexts()
    for n in a.nodes {
      t.label[n.id] = GraphText.label(n)
      if let s = GraphText.shortLabel(n) { t.short[n.id] = s }
    }
    for g in a.groups { t.title[g.circleId] = GraphText.circleTitle(g) }
    return t
  }

  public func resize(_ size: CGSize) {
    guard size != viewport.size, size.width >= 0, size.height >= 0 else { return }
    viewport.resize(to: size)
    changed()
  }

  /// The look the canvas is drawn in.
  public func setDark(_ d: Bool) {
    guard d != dark else { return }
    dark = d
    invalidate()
  }

  /// Glides on (zoom buttons, a circle picked) once the canvas is on screen.
  public var animates: Bool {
    get { viewport.animates }
    set { viewport.animates = newValue }
  }

  // The picture, as the pages and the tests read and move it.
  public var answer: GraphAnswer? {
    get { viewport.answer }
    set {
      if let a = newValue, let l = viewport.layout {
        apply(answer: a, layout: l, insets: viewport.insets, cover: viewport.cover, selection: viewport.selection, highlightGroup: highlightGroup)
      }
    }
  }
  public var selection: GraphPick? {
    get { viewport.selection }
    set { viewport.select(newValue); changed() }
  }
  public var cover: GraphCover? {
    get { viewport.cover }
    set { viewport.cover = newValue }
  }
  public var size: CGSize { viewport.size }
  public var bounds: CGRect { viewport.bounds }
  public var scale: CGFloat { viewport.scale }
  public var fitScale: CGFloat { viewport.fitScale }
  public var zoomLevel: CGFloat { viewport.zoomLevel }
  public var focusedGroup: Int? { viewport.focusedGroup }
  public func shown() -> (visible: Set<String>, lines: Set<String>)? { viewport.shown.map { ($0.visible, $0.lines) } }
  public func isShown(_ id: String) -> Bool { viewport.isShown(id) }
  public func screen(_ id: String) -> CGPoint? { viewport.screen(id) }
  public func screen(_ p: CGPoint) -> CGPoint { viewport.screen(p) }
  public func radius(_ n: GraphNode) -> CGFloat { viewport.radius(n) }
  public func node(at p: CGPoint) -> GraphNode? { viewport.node(at: p) }
  public func edge(at p: CGPoint) -> GraphEdge? { viewport.edge(at: p) }
  public func group(at p: CGPoint) -> Int? { viewport.group(at: p, titles: scene.titleRects(in: viewport)) }
  public func pick(at p: CGPoint) -> GraphPick? { viewport.pick(at: p, titles: scene.titleRects(in: viewport)) }

  /// The names drawn, where they are on screen now (tests: nothing overlaps, nothing leaves the view).
  public var drawnLabels: [String: CGRect] { Dictionary(scene.labels.map { ($0.id, scene.rect($0, in: viewport)) }, uniquingKeysWith: { a, _ in a }) }
  public var drawnTitles: [Int: CGRect] { scene.titleRects(in: viewport) }
  /// The hover card drawn, and what it is for.
  public var drawnTooltip: (pick: GraphPick, rect: CGRect)? { scene.tip.map { ($0.pick, $0.rect) } }

  public func fit(animated: Bool) { viewport.fit(animated: animated); changed() }
  public func zoom(by factor: CGFloat, around p: CGPoint? = nil, animated: Bool = false) { viewport.zoom(by: factor, around: p, animated: animated); changed() }
  public func zoom(toLevel level: CGFloat, around p: CGPoint? = nil, animated: Bool = false) { viewport.zoom(toLevel: level, around: p, animated: animated); changed() }
  public func zoomStep(around p: CGPoint) { viewport.zoomStep(around: p); changed() }
  public func look(at p: CGPoint, level: CGFloat) { viewport.look(at: p, level: level); changed() }
  public func zoomIn() { zoom(by: 1.25, animated: true) }
  public func zoomOut() { zoom(by: 0.8, animated: true) }

  /// Something moved or changed: the circles' count, a glide to run, a new scene to build.
  private func changed() {
    if let n = viewport.shown?.visible.count, n != lastShown {
      lastShown = n
      Task { @MainActor [weak self] in self?.onShown(n) }
    }
    if viewport.glide != nil, glideTimer == nil {
      let t = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] t in
        // The canvas gone mid-glide: the timer goes too.
        guard self != nil else { t.invalidate(); return }
        MainActor.assumeIsolated { self?.glideStep() }
      }
      RunLoop.main.add(t, forMode: .common)
      glideTimer = t
    }
    invalidate()
  }

  private func glideStep() {
    if !viewport.step() { glideTimer?.invalidate(); glideTimer = nil }
    changed()
  }

  // MARK: the scene

  /// A new scene is wanted: built in the background, the newest asked for wins.
  public func invalidate() {
    generation += 1
    guard !building else { return }
    startBuild()
  }

  private func startBuild() {
    building = true
    let v = viewport, h = hovering, d = dark, g = generation
    Task.detached(priority: .userInitiated) { [weak self] in
      let s = GraphScene.build(v, hover: h, dark: d)
      await self?.finish(s, generation: g)
    }
  }

  private func finish(_ s: GraphScene, generation g: Int) {
    building = false
    if g > applied { scene = s; applied = g }
    if generation > applied { startBuild() }
  }

  /// The scene for the picture now, at once (tests, pictures).
  public func buildNow() {
    scene = GraphScene.build(viewport, hover: hovering, dark: dark)
    applied = generation
  }

  // MARK: the pointer (the Mac)

  /// What is under [p] stands out and gets its hover card (nil: the pointer left).
  public func hover(at p: CGPoint?) {
    var h = GraphHover(legendColor: highlightGroup, pointer: p)
    if let p {
      let n = viewport.node(at: p)
      h.node = n?.id
      h.edge = n == nil ? viewport.edge(at: p)?.id : nil
      h.group = n == nil && h.edge == nil ? group(at: p) : nil
      h.tip = h.pick.map(tooltipFor) ?? []
      // The card follows the pointer over something; over nothing there is no card to move.
      if h.pick == nil { h.pointer = nil }
    }
    guard h != hovering else { return }
    hovering = h
    invalidate()
  }

  /// Whether the pointer is over something to click (the pointing hand).
  public var overSomething: Bool { hovering.node != nil || hovering.group != nil }

  public func pointerDown(at p: CGPoint, clicks: Int) {
    let n = viewport.node(at: p)
    if clicks == 2, let n {
      dragging = nil
      onOpen(n)
      return
    }
    if clicks == 2, viewport.answer?.ranked == true {
      // Circles: a double-click on empty space zooms in a step (more people), another, then back to the whole picture.
      dragging = nil
      zoomStep(around: p)
      return
    }
    dragging = (p, n?.id, false, n.flatMap { viewport.point($0.id) } ?? viewport.centre)
  }

  /// Returns whether something is being dragged (the closed hand).
  @discardableResult
  public func pointerDragged(to p: CGPoint) -> Bool {
    guard var d = dragging else { return false }
    let dx = p.x - d.start.x, dy = p.y - d.start.y
    if !d.moved, hypot(dx, dy) < 3 { return false }
    d.moved = true
    dragging = d
    if let id = d.node {
      // A dot dragged stays where it is put.
      viewport.place(id, at: CGPoint(x: d.origin.x + dx / (viewport.scale * viewport.aspect), y: d.origin.y + dy / viewport.scale))
      hovering.node = id
    } else {
      viewport.pan(by: CGSize(width: d.origin.x + dx - viewport.centre.x, height: d.origin.y + dy - viewport.centre.y))
    }
    changed()
    return true
  }

  public func pointerUp(at p: CGPoint) {
    defer { dragging = nil }
    guard let d = dragging, !d.moved else { return }
    onPick(pick(at: p))
  }

  /// A wheel or a trackpad: ⌘ (or a mouse wheel) zooms around the pointer, as Maps does; else it moves the picture.
  public func scroll(dx: CGFloat, dy: CGFloat, precise: Bool, command: Bool, at p: CGPoint) {
    if command || !precise {
      let delta = precise ? dy / 120 : dy / 12
      zoom(by: pow(1.25, delta), around: p)
      return
    }
    viewport.pan(by: CGSize(width: dx, height: dy))
    changed()
  }

  public func magnify(by m: CGFloat, at p: CGPoint) { zoom(by: 1 + m, around: p) }

  /// A key on the canvas: Esc clears, + and − zoom, 0 fits. Returns whether it was one of them.
  public func key(_ c: String) -> Bool {
    switch c {
    case "\u{1b}": onPick(nil)
    case "+", "=": zoom(by: 1.25, animated: true)
    case "-": zoom(by: 0.8, animated: true)
    case "0": fit(animated: true)
    default: return false
    }
    return true
  }

  // MARK: fingers (the iPhone)

  public func touchMoved(to p: CGPoint, at time: Date = Date()) {
    let first = touch.start == nil
    if case .pan(let d)? = touch.moved(to: p, at: time) {
      viewport.pan(by: d)
      changed()
    }
    if first {
      holdTask?.cancel()
      holdTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: UInt64(GraphTouch.hold * 1_000_000_000) + 10_000_000)
        guard !Task.isCancelled, let self else { return }
        self.touchTick(at: Date())
      }
    }
  }

  public func touchTick(at time: Date) {
    if case .longPress(let p)? = touch.tick(at: time) { onLongPress(pick(at: p), p) }
  }

  public func touchEnded(at p: CGPoint, at time: Date = Date()) {
    holdTask?.cancel()
    holdTask = nil
    guard case .tap(let q)? = touch.ended(at: p, at: time) else { return }
    tap(at: q)
  }

  /// A tap: a person opens (the iPhone), else what is under it is picked, and empty space clears.
  public func tap(at p: CGPoint) {
    let picked = pick(at: p)
    if tapOpens, case .node(let id)? = picked, let n = viewport.node(id) { onOpen(n); return }
    onPick(picked)
  }

  public func pinchChanged(_ magnification: CGFloat, at p: CGPoint) {
    if !touch.pinching { touch.pinchBegan(); pinchLast = 1; holdTask?.cancel() }
    guard magnification > 0, pinchLast > 0 else { return }
    zoom(by: magnification / pinchLast, around: p)
    pinchLast = magnification
  }

  public func pinchEnded() {
    touch.pinchEnded()
    pinchLast = 1
  }
}

// MARK: measuring

/// The canvas's text, measured with the fonts it is drawn in (CoreText: safe off the main thread). Sizes are kept.
final class GraphTextMeasure: @unchecked Sendable {
  static let shared = GraphTextMeasure()
  private let lock = NSLock()
  private var sizes: [String: CGSize] = [:]

  static let measure = GraphMeasure(size: { shared.size($0, $1) }, block: { shared.block($0, $1) })

  func size(_ s: String, _ f: GraphFont) -> CGSize {
    let key = "\(f)|" + s
    lock.lock()
    if let c = sizes[key] { lock.unlock(); return c }
    lock.unlock()
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): GraphFonts.font(f)]))
    var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
    let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
    let out = CGSize(width: w, height: ascent + descent + leading)
    lock.lock()
    if sizes.count > 4000 { sizes = [:] }
    sizes[key] = out
    lock.unlock()
    return out
  }

  func block(_ lines: [String], _ width: CGFloat) -> CGSize {
    let setter = CTFramesetterCreateWithAttributedString(GraphTextMeasure.card(lines, title: nil, body: nil))
    return CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil, CGSize(width: width, height: 400), nil)
  }

  /// The hover card's text: its first line the title (12 semibold), the others 11, a point apart.
  static func card(_ lines: [String], title: CGColor?, body: CGColor?) -> CFAttributedString {
    let out = NSMutableAttributedString()
    var spacing: CGFloat = 1
    let para = withUnsafeBytes(of: &spacing) { p -> CTParagraphStyle in
      var setting = CTParagraphStyleSetting(spec: .lineSpacingAdjustment, valueSize: MemoryLayout<CGFloat>.size, value: p.baseAddress!)
      return CTParagraphStyleCreate(&setting, 1)
    }
    for (i, l) in lines.enumerated() {
      var a: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): GraphFonts.font(i == 0 ? .strong : .label),
        NSAttributedString.Key(kCTParagraphStyleAttributeName as String): para,
      ]
      if let c = i == 0 ? title : body { a[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = c }
      out.append(NSAttributedString(string: (i > 0 ? "\n" : "") + l, attributes: a))
    }
    return out as CFAttributedString
  }
}

// MARK: painting

/// Paints a scene on a SwiftUI Canvas, each piece moved to the viewport's picture (the scene may be a frame behind).
@MainActor enum GraphPainter {
  static func paint(_ s: GraphScene, _ v: GraphViewport, in ctx: inout GraphicsContext, size: CGSize, dark: Bool) {
    func ink(_ i: GraphInk, _ a: CGFloat = 1) -> Color { Color(cgColor: GraphPlatform.color(i, dark: dark)).opacity(Double(a)) }
    let background = ink(.background)
    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(background))
    let current = s.isCurrent(for: v)
    func at(_ p: CGPoint) -> CGPoint { current ? p : s.map(p, to: v) }

    for r in s.regions {
      let c = at(r.centre), rad = current ? r.radius : s.mapLength(r.radius, to: v)
      let shape = Path(ellipseIn: CGRect(x: c.x - rad, y: c.y - rad, width: 2 * rad, height: 2 * rad))
      ctx.fill(shape, with: .color(ink(r.fill, r.fillAlpha)))
      if r.strokeWidth > 0, r.strokeAlpha > 0 { ctx.stroke(shape, with: .color(ink(r.fill, r.strokeAlpha)), lineWidth: r.strokeWidth) }
    }
    for l in s.lines {
      var p = Path()
      p.move(to: at(l.a)); p.addLine(to: at(l.b))
      ctx.stroke(p, with: .color(ink(l.ink, l.alpha)),
                 style: StrokeStyle(lineWidth: l.width, lineCap: l.round ? .round : .butt, dash: l.dashed ? [4, 3] : []))
    }
    for d in s.dots {
      let c = at(d.centre), r = d.radius
      let rect = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
      let shape = d.shape == .square
        ? Path(roundedRect: rect.insetBy(dx: r * 0.08, dy: r * 0.08), cornerRadius: r * 0.32, style: .circular)
        : Path(ellipseIn: rect)
      if d.shape == .ring {
        // A topic is a ring: something talked about, not someone.
        ctx.fill(shape, with: .color(background))
        ctx.fill(shape, with: .color(ink(d.ink, 0.28 * d.alpha)))
        ctx.stroke(shape, with: .color(ink(d.ink, d.alpha)), lineWidth: 2)
      } else {
        ctx.fill(shape, with: .color(ink(d.ink, d.alpha)))
        // A thin edge in the background colour keeps touching dots apart.
        if d.edgeAlpha > 0 { ctx.stroke(shape, with: .color(ink(.background, d.edgeAlpha)), lineWidth: 1.5) }
      }
      if d.hole { ctx.fill(Path(ellipseIn: rect.insetBy(dx: r * 0.55, dy: r * 0.55)), with: .color(ink(.background, d.alpha))) }
      for g in d.rings {
        ctx.stroke(Path(ellipseIn: rect.insetBy(dx: -g.outset, dy: -g.outset)), with: .color(ink(g.ink, g.alpha)), lineWidth: g.width)
      }
    }
    let texts = s.captions + s.titles + s.labels
    ctx.withCGContext { cg in
      for t in texts {
        let r = current ? t.rect : s.rect(t, in: v)
        let o = CGPoint(x: t.origin.x + r.minX - t.rect.minX, y: t.origin.y + r.minY - t.rect.minY)
        draw(t, at: o, in: cg, dark: dark)
      }
    }
    for t in s.titles where t.underline != nil {
      let r = current ? t.rect : s.rect(t, in: v)
      var u = Path()
      u.move(to: CGPoint(x: r.minX + 2, y: r.maxY + 1)); u.addLine(to: CGPoint(x: r.maxX - 2, y: r.maxY + 1))
      ctx.stroke(u, with: .color(ink(t.underline!)), lineWidth: 1.5)
    }
    if let tip = s.tip { paintTip(tip, in: &ctx, dark: dark) }
  }

  /// One line of text with its halo, its top left at [o] (CoreText, in the canvas's y-down points).
  static func draw(_ t: GraphScene.Text, at o: CGPoint, in cg: CGContext, dark: Bool) {
    let font = GraphFonts.font(t.font)
    let ascent = CTFontGetAscent(font)
    func line(_ attrs: [NSAttributedString.Key: Any]) -> CTLine {
      var a = attrs
      a[NSAttributedString.Key(kCTFontAttributeName as String)] = font
      let l = CTLineCreateWithAttributedString(NSAttributedString(string: t.string, attributes: a))
      guard let w = t.maxWidth, CGFloat(CTLineGetTypographicBounds(l, nil, nil, nil)) > w + 0.5 else { return l }
      let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: a))
      return CTLineCreateTruncatedLine(l, Double(w), .end, token) ?? l
    }
    cg.saveGState()
    cg.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    cg.textPosition = CGPoint(x: o.x, y: o.y + ascent)
    if t.halo > 0 {
      let bg = GraphPlatform.color(.background, dark: dark)
      CTLineDraw(line([NSAttributedString.Key(kCTStrokeWidthAttributeName as String): t.halo,
                       NSAttributedString.Key(kCTStrokeColorAttributeName as String): bg,
                       NSAttributedString.Key(kCTForegroundColorAttributeName as String): bg]), cg)
      cg.textPosition = CGPoint(x: o.x, y: o.y + ascent)
    }
    CTLineDraw(line([NSAttributedString.Key(kCTForegroundColorAttributeName as String): GraphPlatform.color(t.ink, dark: dark)]), cg)
    cg.restoreGState()
  }

  /// The hover card: a rounded card with a soft shadow and a hairline, its text inside.
  static func paintTip(_ tip: GraphScene.Tip, in ctx: inout GraphicsContext, dark: Bool) {
    let r = tip.rect
    let shape = Path(roundedRect: r, cornerRadius: 8, style: .circular)
    ctx.drawLayer { l in
      l.addFilter(.shadow(color: .black.opacity(0.25), radius: 4, x: 0, y: 2))
      l.fill(shape, with: .color(Color(cgColor: GraphPlatform.color(.card, dark: dark))))
    }
    ctx.stroke(shape, with: .color(Color(cgColor: GraphPlatform.color(.separator, dark: dark))), lineWidth: 1)
    let text = GraphTextMeasure.card(tip.lines, title: GraphPlatform.color(.label, dark: dark), body: GraphPlatform.color(.secondary, dark: dark))
    let box = r.insetBy(dx: 10, dy: 7)
    ctx.withCGContext { cg in
      cg.saveGState()
      // CoreText lays a frame out y-up: flip around the box's middle, so the box maps onto itself.
      cg.translateBy(x: 0, y: box.minY + box.maxY)
      cg.scaleBy(x: 1, y: -1)
      cg.textMatrix = .identity
      let setter = CTFramesetterCreateWithAttributedString(text)
      let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), CGPath(rect: box, transform: nil), nil)
      CTFrameDraw(frame, cg)
      cg.restoreGState()
    }
  }
}

// MARK: the view

/// The canvas in a page: the answer and its layout drawn, what is picked, the room the page's panels take; the Mac's
/// pointer or the iPhone's fingers on it.
public struct GraphCanvas: View {
  let answer: GraphAnswer
  let layout: GraphLayout
  var selection: GraphPick?
  var highlightGroup: Int?
  var insets: GraphInsets
  var cover: GraphCover?
  let model: GraphCanvasModel
  let pick: (GraphPick?) -> Void
  let open: (GraphNode) -> Void
  var shown: (Int) -> Void
  var longPress: (GraphPick?, CGPoint) -> Void
  var tooltip: (GraphPick, GraphAnswer) -> [String]

  public init(answer: GraphAnswer, layout: GraphLayout, selection: GraphPick? = nil, highlightGroup: Int? = nil, insets: GraphInsets = GraphInsets(),
              cover: GraphCover? = nil, model: GraphCanvasModel, pick: @escaping (GraphPick?) -> Void, open: @escaping (GraphNode) -> Void,
              shown: @escaping (Int) -> Void = { _ in }, longPress: @escaping (GraphPick?, CGPoint) -> Void = { _, _ in },
              tooltip: @escaping (GraphPick, GraphAnswer) -> [String] = { GraphText.tooltip($0, in: $1) }) {
    self.answer = answer; self.layout = layout; self.selection = selection; self.highlightGroup = highlightGroup; self.insets = insets
    self.cover = cover; self.model = model; self.pick = pick; self.open = open; self.shown = shown; self.longPress = longPress; self.tooltip = tooltip
  }

  private struct Inputs: Equatable {
    var answer: GraphAnswer, layout: GraphLayout, selection: GraphPick?, highlight: Int?, insets: GraphInsets, cover: GraphCover?
  }

  public var body: some View {
    // The drawing reads the picture (it changes every frame of a pinch); this view only the page's state.
    GraphCanvasDrawing(model: model)
      .overlay { input }
      .onGeometryChange(for: CGSize.self) { $0.size } action: { model.resize($0) }
      .onAppear {
        model.animates = true
        sync()
      }
      .onDisappear { model.animates = false }
      .onChange(of: Inputs(answer: answer, layout: layout, selection: selection, highlight: highlightGroup, insets: insets, cover: cover)) { sync() }
      .accessibilityElement()
      .accessibilityLabel(answer.title)
      .accessibilityAddTraits(.isImage)
  }

  private func sync() {
    model.onPick = pick
    model.onOpen = open
    model.onShown = shown
    model.onLongPress = longPress
    let a = answer, tip = tooltip
    model.tooltipFor = { tip($0, a) }
    model.apply(answer: answer, layout: layout, insets: insets, cover: cover, selection: selection, highlightGroup: highlightGroup)
  }

  @ViewBuilder private var input: some View {
    #if os(macOS)
    GraphPointerLayer(model: model)
    #else
    Color.clear
      .contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
        .onChanged { model.touchMoved(to: $0.location, at: $0.time) }
        .onEnded { model.touchEnded(at: $0.location, at: $0.time) })
      .simultaneousGesture(MagnifyGesture()
        .onChanged { model.pinchChanged($0.magnification, at: $0.startLocation) }
        .onEnded { _ in model.pinchEnded() })
    #endif
  }
}

/// The canvas itself: the last scene, moved to the picture now.
struct GraphCanvasDrawing: View {
  let model: GraphCanvasModel
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    let v = model.viewport, s = model.scene, dark = scheme == .dark
    Canvas { ctx, size in MainActor.assumeIsolated { GraphPainter.paint(s, v, in: &ctx, size: size, dark: dark) } }
      .onChange(of: dark, initial: true) { model.setDark(dark) }
  }
}

#if os(macOS)
// MARK: the Mac's pointer

/// The Mac's pointer on the canvas: an AppKit view over it, the same size and origin (so a click's point is the
/// canvas's), passing the mouse, the wheel, the trackpad's pinch and the keys to the model, and setting the cursor.
public final class GraphPointerView: NSView {
  public let model: GraphCanvasModel

  public init(model: GraphCanvasModel) {
    self.model = model
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) { fatalError() }

  public override var isFlipped: Bool { true }
  public override var acceptsFirstResponder: Bool { true }

  public override func updateTrackingAreas() {
    super.updateTrackingAreas()
    for t in trackingAreas { removeTrackingArea(t) }
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }

  private func local(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }
  private func cursor() { (model.overSomething ? NSCursor.pointingHand : NSCursor.arrow).set() }

  public override func mouseMoved(with e: NSEvent) { model.hover(at: local(e)); cursor() }
  public override func mouseExited(with e: NSEvent) { model.hover(at: nil); cursor() }
  public override func mouseDown(with e: NSEvent) {
    window?.makeFirstResponder(self)
    model.pointerDown(at: local(e), clicks: e.clickCount)
  }
  public override func mouseDragged(with e: NSEvent) { if model.pointerDragged(to: local(e)) { NSCursor.closedHand.set() } }
  public override func mouseUp(with e: NSEvent) {
    model.pointerUp(at: local(e))
    cursor()
  }
  public override func scrollWheel(with e: NSEvent) {
    model.scroll(dx: e.scrollingDeltaX, dy: e.scrollingDeltaY, precise: e.hasPreciseScrollingDeltas, command: e.modifierFlags.contains(.command), at: local(e))
  }
  public override func magnify(with e: NSEvent) { model.magnify(by: e.magnification, at: local(e)) }
  public override func keyDown(with e: NSEvent) { if !model.key(e.charactersIgnoringModifiers ?? "") { super.keyDown(with: e) } }
  public override func cancelOperation(_ sender: Any?) { model.onPick(nil) }
}

/// The pointer view in SwiftUI.
struct GraphPointerLayer: NSViewRepresentable {
  let model: GraphCanvasModel
  func makeNSView(context: Context) -> GraphPointerView { GraphPointerView(model: model) }
  func updateNSView(_ v: GraphPointerView, context: Context) {}
}
#endif
