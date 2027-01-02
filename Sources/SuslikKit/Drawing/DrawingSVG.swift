import CoreGraphics
import CoreText
import Foundation

/// Free drawing: an `<svg>` of a drawing's markup, its shapes and words in its own units. Nothing outside the allowed
/// elements is drawn, and a reference only ever means something inside the same picture.
struct DrawingSVG {
  private let node: DrawingNode
  private let partial: Bool
  /// What is shown of it, in its own units.
  private let view: CGRect
  /// Its natural size in points.
  let size: CGSize
  private let hasWords: Bool
  private let w: DrawingBox.Length?

  init?(_ node: DrawingNode, partial: Bool) {
    self.node = node
    self.partial = partial
    let box = DrawingNumber.list(node["viewbox"], max: 4)
    let w = DrawingNumber.value(node["w"] ?? node["width"]), h = DrawingNumber.value(node["h"] ?? node["height"])
    if box.count == 4, box[2] > 0.01, box[3] > 0.01 {
      view = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
    } else if let w, let h, w > 0, h > 0, !(node["w"]?.contains("%") ?? false), !(node["h"]?.contains("%") ?? false) {
      view = CGRect(x: 0, y: 0, width: w, height: h)
    } else {
      // No size anywhere: what it draws says, once it is whole.
      if partial { return nil }
      let canvas = DrawingCanvas()
      var painter = Painter(node, partial: false, view: CGRect(x: -1e5, y: -1e5, width: 2e5, height: 2e5), canvas: canvas)
      painter.content(of: node, .init())
      let bounds = canvas.bounds
      guard !bounds.isNull, bounds.width > 0.01 || bounds.height > 0.01 else { return nil }
      view = CGRect(x: bounds.minX, y: bounds.minY, width: max(1, bounds.width), height: max(1, bounds.height))
    }
    self.w = DrawingBox.Length(node["w"])
    size = CGSize(width: min(DrawingLayout.maxWidth, max(1, view.width)), height: view.height)
    func words(_ n: DrawingNode) -> Bool { n.nodes.contains { $0.tag == "text" || words($0) } }
    hasWords = words(node)
  }

  /// Words in a picture can be read down to a bit over half their size.
  var least: CGFloat {
    if case .units(let u)? = w { return u <= 160 ? u : max(160, min(u, 700) * (hasWords ? 0.6 : 0.3)) }
    return hasWords ? min(size.width, 420) * 0.6 : min(size.width * 0.3, 40)
  }

  func height(width: CGFloat, asked: DrawingBox.Length?) -> CGFloat {
    if case .units(let u)? = asked, u > 0 { return min(u, DrawingLayout.maxHeight) }
    return min(DrawingLayout.maxHeight, max(1, width * view.height / view.width))
  }

  /// The widest it gets: no limit when it was given a width.
  func most(asked: DrawingBox.Length?) -> CGFloat {
    guard w == nil else { return .infinity }
    let most = view.width * DrawingLook.enlarged
    guard case .units? = asked else { return most }
    return min(most, height(width: most, asked: asked) * view.width / view.height)
  }

  func paint(_ rect: CGRect, _ canvas: DrawingCanvas) {
    let k = min(rect.width / view.width, rect.height / view.height)
    guard k > 0, k.isFinite else { return }
    canvas.add(.save)
    canvas.add(.clip(CGPath(rect: rect.insetBy(dx: -2, dy: -2), transform: nil)))
    canvas.add(.transform(CGAffineTransform(translationX: rect.midX - view.midX * k, y: rect.midY - view.midY * k).scaledBy(x: k, y: k)))
    var painter = Painter(node, partial: partial, view: view, canvas: canvas, scale: k)
    painter.content(of: node, .init())
    canvas.add(.restore)
  }

  /// An icon: line art 24 by 24, in one colour.
  static func icon(_ art: DrawingNode, _ color: Drawing.Paint, line: CGFloat, in rect: CGRect, _ canvas: DrawingCanvas) {
    canvas.add(.save)
    canvas.add(.transform(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.width / 24, y: rect.height / 24)))
    var look = Look()
    look.fill = nil
    look.stroke = color
    look.line = .init(width: line, cap: .round, join: .round)
    var painter = Painter(art, partial: false, view: CGRect(x: 0, y: 0, width: 24, height: 24), canvas: canvas)
    painter.content(of: art, look)
    canvas.add(.restore)
  }

  /// What an element inherits.
  struct Look {
    var fill: Drawing.Paint? = .color(.text)
    var stroke: Drawing.Paint?
    var fillOpacity: CGFloat = 1
    var strokeOpacity: CGFloat = 1
    var line = Drawing.Stroke()
    var current = DrawingColor.text
    var evenOdd = false
    var fontSize: CGFloat = 16
    var weight: CGFloat = 400
    var italic = false
    var mono = false
    var anchor = DrawingBox.Align.start
    var baseline = ""
    var markers: [String: String] = [:]
    /// From the element's own units to the picture's.
    var place = CGAffineTransform.identity
  }

  // MARK: painter

  struct Painter {
    private let partial: Bool
    private let view: CGRect
    private let canvas: DrawingCanvas
    private var named: [String: DrawingNode] = [:]
    private var gradients: [String: Drawing.Gradient] = [:]
    /// The rectangles drawn so far, in the picture's units: words inside one stay inside it.
    private var rects: [CGRect] = []
    /// What is filled so far, in the picture's units: words on a shape are made clear against it.
    private var fills: [(box: CGRect, path: CGPath, back: CGAffineTransform, color: DrawingColor)] = []
    private var depth = 0
    /// Points a unit of the picture takes: letters are made at the size they are seen at (the system's font draws small
    /// ones wider and looser, which looks wrong enlarged).
    private let scale: CGFloat

    init(_ root: DrawingNode, partial: Bool, view: CGRect, canvas: DrawingCanvas, scale: CGFloat = 1) {
      self.partial = partial; self.view = view; self.canvas = canvas; self.scale = min(8, max(0.2, scale))
      func collect(_ n: DrawingNode, _ into: inout [String: DrawingNode]) {
        for k in n.nodes {
          if let id = k["id"], !id.isEmpty, into[id] == nil, k.closed || !partial { into[id] = k }
          collect(k, &into)
        }
      }
      collect(root, &named)
    }

    private static let hidden: Set<String> = ["defs", "title", "desc", "metadata", "lineargradient", "radialgradient", "marker", "clippath", "stop", "symbol",
                                              "mask", "pattern", "filter", "image", "img", "use"]

    mutating func content(of node: DrawingNode, _ look: Look) {
      for k in node.nodes { element(k, look) }
    }

    private mutating func element(_ node: DrawingNode, _ inherited: Look) {
      guard !canvas.isFull, !Self.hidden.contains(node.tag) else { return }
      // Being written: words wait for their end, and a shape for the colours it names.
      if partial, node.tag == "text" && !node.closed || waitsForName(node) { return }
      var look = inherited
      read(node, &look)
      let moved = DrawingSVG.transform(node["transform"])
      if let moved {
        canvas.add(.save)
        canvas.add(.transform(moved))
        look.place = moved.concatenating(look.place)
      }
      defer { if moved != nil { canvas.add(.restore) } }
      let shape = self.shape(node)
      let clip = clip(node, over: shape?.boundingBoxOfPath)
      if let clip {
        canvas.add(.save)
        canvas.add(.clip(clip))
      }
      defer { if clip != nil { canvas.add(.restore) } }
      let opacity = min(1, max(0, DrawingNumber.value(node["opacity"]) ?? 1))
      if opacity < 1 { canvas.add(.beginGroup(opacity)) }
      defer { if opacity < 1 { canvas.add(.endGroup) } }
      if let shape {
        paint(shape, node, look)
      } else if node.tag == "text" {
        words(node, look)
      } else if Self.shapes.contains(node.tag) {
        return
      } else {
        content(of: node, look)
      }
    }

    private static let shapes: Set<String> = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path"]

    private func waitsForName(_ node: DrawingNode) -> Bool {
      for key in ["fill", "stroke", "clip-path", "marker-start", "marker-mid", "marker-end"] {
        if let id = reference(node[key]), named[id] == nil { return true }
      }
      return false
    }

    // MARK: attributes

    private func reference(_ s: String?) -> String? {
      guard let s = s?.trimmingCharacters(in: .whitespaces), s.lowercased().hasPrefix("url("), let end = s.firstIndex(of: ")") else { return nil }
      let id = s[s.index(s.startIndex, offsetBy: 4)..<end].trimmingCharacters(in: CharacterSet(charactersIn: "'\" "))
      return id.hasPrefix("#") ? String(id.dropFirst()) : nil
    }

    private mutating func paint(_ s: String, _ look: Look) -> Drawing.Paint? {
      if s.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("url(") {
        if let id = reference(s), let g = gradient(id) { return .gradient(g) }
        // What SVG says after the address is used when there is nothing there.
        let rest = s[(s.firstIndex(of: ")").map(s.index(after:)) ?? s.endIndex)...].trimmingCharacters(in: .whitespaces)
        return DrawingColor.parse(rest.isEmpty ? "text" : rest, current: look.current).map { .color($0) }
      }
      return DrawingColor.parse(s, current: look.current).map { .color($0) }
    }

    private mutating func read(_ node: DrawingNode, _ look: inout Look) {
      if let c = node["color"], let color = DrawingColor.parse(c, current: look.current) { look.current = color }
      if let s = node["fill"], s != "inherit" { look.fill = paint(s, look) }
      if let s = node["stroke"], s != "inherit" { look.stroke = paint(s, look) }
      func part(_ k: String) -> CGFloat? { node[k].flatMap { s in DrawingNumber.read(s).map { min(1, max(0, $1.hasPrefix("%") ? $0 / 100 : $0)) } } }
      if let v = part("fill-opacity") { look.fillOpacity = v }
      if let v = part("stroke-opacity") { look.strokeOpacity = v }
      if let v = DrawingNumber.value(node["stroke-width"]) { look.line.width = max(0, v) }
      switch node["stroke-linecap"] { case "round": look.line.cap = .round; case "square": look.line.cap = .square; case "butt": look.line.cap = .butt; default: break }
      switch node["stroke-linejoin"] { case "round": look.line.join = .round; case "bevel": look.line.join = .bevel; case "miter": look.line.join = .miter; default: break }
      if let s = node["stroke-dasharray"] {
        var dash = DrawingNumber.list(s, max: 16).map { max(0, $0) }
        if dash.count % 2 == 1 { dash += dash }
        // Dashes finer than a hair along a long line would be millions of pieces.
        look.line.dash = dash.reduce(0, +) >= 0.5 ? dash : []
      }
      if let v = DrawingNumber.value(node["stroke-dashoffset"]) { look.line.phase = v }
      switch node["fill-rule"] { case "evenodd": look.evenOdd = true; case "nonzero": look.evenOdd = false; default: break }
      if let v = DrawingNumber.value(node["font-size"]), v > 0 { look.fontSize = min(2000, v) }
      if let s = node["font-weight"] { look.weight = DrawingText.weight(s) }
      if let s = node["font-style"] { look.italic = s == "italic" || s == "oblique" }
      if let s = node["font-family"]?.lowercased() { look.mono = s.contains("mono") || s.contains("courier") || s.contains("menlo") }
      switch node["text-anchor"] { case "start": look.anchor = .start; case "middle": look.anchor = .center; case "end": look.anchor = .end; default: break }
      if let s = node["dominant-baseline"] { look.baseline = s }
      for key in ["marker-start", "marker-mid", "marker-end"] { if let s = node[key] { look.markers[key] = s } }
    }

    // MARK: shapes

    /// A length of the picture: units, or a percentage of its width, its height or (a radius) both.
    private func length(_ s: String?, _ whole: CGFloat) -> CGFloat? {
      guard let s, let (v, rest) = DrawingNumber.read(s) else { return nil }
      return rest.hasPrefix("%") ? v / 100 * whole : v
    }

    private func shape(_ node: DrawingNode) -> CGPath? {
      let w = view.width, h = view.height, both = sqrt((w * w + h * h) / 2)
      func x(_ k: String) -> CGFloat { length(node[k], w) ?? 0 }
      func y(_ k: String) -> CGFloat { length(node[k], h) ?? 0 }
      switch node.tag {
      case "rect":
        let size = CGSize(width: x("width"), height: y("height"))
        guard size.width > 0, size.height > 0 else { return nil }
        let rx = length(node["rx"], w), ry = length(node["ry"], h)
        return DrawingPath.rounded(CGRect(origin: CGPoint(x: x("x"), y: y("y")), size: size), rx ?? ry ?? 0, ry ?? rx ?? 0)
      case "circle":
        guard let r = length(node["r"], both), r > 0 else { return nil }
        return CGPath(ellipseIn: CGRect(x: x("cx") - r, y: y("cy") - r, width: 2 * r, height: 2 * r), transform: nil)
      case "ellipse":
        guard let rx = length(node["rx"] ?? node["ry"], w), let ry = length(node["ry"] ?? node["rx"], h), rx > 0, ry > 0 else { return nil }
        return CGPath(ellipseIn: CGRect(x: x("cx") - rx, y: y("cy") - ry, width: 2 * rx, height: 2 * ry), transform: nil)
      case "line":
        return DrawingPath.points([x("x1"), y("y1"), x("x2"), y("y2")], closed: false)
      case "polyline", "polygon":
        let p = DrawingPath.points(DrawingNumber.list(node["points"]), closed: node.tag == "polygon")
        return p.isEmpty ? nil : p
      case "path":
        guard let d = node["d"] else { return nil }
        let p = DrawingPath.parse(d)
        return p.isEmpty ? nil : p
      default: return nil
      }
    }

    private static func faded(_ p: Drawing.Paint, _ by: CGFloat) -> Drawing.Paint {
      guard by < 1 else { return p }
      switch p {
      case .color(let c): return .color(c.faded(by))
      case .ink(let c, let ink): return .ink(c.faded(by), ink)
      case .gradient(var g):
        g.stops = g.stops.map { ($0.at, $0.color.faded(by)) }
        return .gradient(g)
      }
    }

    private mutating func paint(_ path: CGPath, _ node: DrawingNode, _ look: Look) {
      if let fill = look.fill, node.tag != "line", look.fillOpacity > 0 {
        let paint = Self.faded(fill, look.fillOpacity)
        canvas.add(.fill(path, paint, evenOdd: look.evenOdd))
        note(path, paint, look)
      }
      if let stroke = look.stroke, look.line.width > 0, look.strokeOpacity > 0 {
        canvas.add(.stroke(path, Self.faded(stroke, look.strokeOpacity), look.line))
      }
      if node.tag == "rect", look.fill != nil || look.stroke != nil { rects.append(path.boundingBoxOfPath.applying(look.place)) }
      if !look.markers.isEmpty, ["line", "polyline", "polygon", "path"].contains(node.tag) { markers(path, look) }
    }

    private mutating func note(_ path: CGPath, _ paint: Drawing.Paint, _ look: Look) {
      let t = look.place
      guard depth == 0, fills.count < 400, abs(t.a * t.d - t.b * t.c) > 1e-9 else { return }
      let color: DrawingColor? = switch paint {
      case .color(let c), .ink(let c, _): c
      case .gradient(let g): g.stops.isEmpty ? nil : g.stops[g.stops.count / 2].color
      }
      if let color { fills.append((path.boundingBoxOfPath.applying(t), path, t.inverted(), color)) }
    }

    private mutating func markers(_ path: CGPath, _ look: Look) {
      guard depth == 0 else { return }
      let arts = ["marker-start", "marker-mid", "marker-end"].map { k in look.markers[k].flatMap(reference).flatMap { named[$0] }.flatMap { $0.tag == "marker" ? $0 : nil } }
      guard arts.contains(where: { $0 != nil }) else { return }
      let vertices = DrawingPath.vertices(path)
      for (i, v) in vertices.enumerated() {
        let last = i == vertices.count - 1
        guard !canvas.isFull else { return }
        if i == 0, let m = arts[0] { mark(m, v, look, start: true) }
        if i > 0, !last, let m = arts[1] { mark(m, v, look, start: false) }
        if last, let m = arts[2] { mark(m, v, look, start: false) }
      }
    }

    private mutating func mark(_ m: DrawingNode, _ v: DrawingPath.Vertex, _ look: Look, start: Bool) {
      let w = max(0, DrawingNumber.value(m["markerwidth"]) ?? 3), h = max(0, DrawingNumber.value(m["markerheight"]) ?? 3)
      guard w > 0, h > 0 else { return }
      let units = m["markerunits"] == "userSpaceOnUse" ? 1 : look.line.width
      var turn: CGFloat = 0
      let orient = m["orient"] ?? "0"
      if orient.hasPrefix("auto") {
        func angle(_ v: CGVector) -> CGFloat { atan2(v.dy, v.dx) }
        switch (v.into, v.out) {
        case (let a?, let b?):
          // Halfway between coming in and going out.
          let x = cos(angle(a)) + cos(angle(b)), y = sin(angle(a)) + sin(angle(b))
          turn = atan2(y, x)
        case (let a?, nil): turn = angle(a)
        case (nil, let b?): turn = angle(b)
        default: break
        }
        if start, orient == "auto-start-reverse" { turn += .pi }
      } else { turn = (DrawingNumber.value(orient) ?? 0) * .pi / 180 }
      let box = DrawingNumber.list(m["viewbox"], max: 4)
      var k: CGFloat = 1
      var shown: CGRect?
      if box.count == 4, box[2] > 0, box[3] > 0 {
        k = min(w / box[2], h / box[3])
        shown = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
      }
      let ref = CGPoint(x: DrawingNumber.value(m["refx"]) ?? 0, y: DrawingNumber.value(m["refy"]) ?? 0)
      let t = CGAffineTransform(translationX: v.point.x, y: v.point.y).rotated(by: turn).scaledBy(x: units * k, y: units * k).translatedBy(x: -ref.x, y: -ref.y)
      canvas.add(.save)
      canvas.add(.transform(t))
      canvas.add(.clip(CGPath(rect: shown ?? CGRect(x: 0, y: 0, width: w, height: h), transform: nil)))
      var own = Look()
      read(m, &own)
      // A head without a colour of its own has its line's.
      if m["fill"] == nil, let s = look.stroke { own.fill = s }
      if case .color(let c)? = look.stroke { own.current = c }
      own.place = t.concatenating(look.place)
      depth += 1
      content(of: m, own)
      depth -= 1
      canvas.add(.restore)
    }

    private func clip(_ node: DrawingNode, over box: CGRect?) -> CGPath? {
      guard let id = reference(node["clip-path"]), let c = named[id], c.tag == "clippath" else { return nil }
      let out = CGMutablePath()
      var t = DrawingSVG.transform(c["transform"]) ?? .identity
      if c["clippathunits"] == "objectBoundingBox", let box { t = t.concatenating(CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY)) }
      func add(_ n: DrawingNode, _ t: CGAffineTransform) {
        for k in n.nodes {
          let t = (DrawingSVG.transform(k["transform"]) ?? .identity).concatenating(t)
          if let p = shape(k) { out.addPath(p, transform: t) } else if k.tag == "g" { add(k, t) }
        }
      }
      add(c, t)
      return out
    }

    private mutating func gradient(_ id: String) -> Drawing.Gradient? {
      if let hit = gradients[id] { return hit }
      guard let n = named[id], n.tag == "lineargradient" || n.tag == "radialgradient" else { return nil }
      let inBox = n["gradientunits"] != "userSpaceOnUse"
      func at(_ k: String, _ other: CGFloat, _ whole: CGFloat) -> CGFloat {
        guard let s = n[k], let (v, rest) = DrawingNumber.read(s) else { return other * (inBox ? 1 : whole) }
        return rest.hasPrefix("%") ? v / 100 * (inBox ? 1 : whole) : v
      }
      let w = view.width, h = view.height
      var stops: [(at: CGFloat, color: DrawingColor)] = []
      for s in n.nodes where s.tag == "stop" && stops.count < 64 {
        let (v, rest) = s["offset"].flatMap(DrawingNumber.read) ?? (0, "")
        let place = min(1, max(stops.last?.at ?? 0, rest.hasPrefix("%") ? v / 100 : v))
        let color = DrawingColor.parse(s["stop-color"] ?? "#000", current: .text) ?? .named(.bg, opacity: 0)
        stops.append((place, color.faded(min(1, max(0, DrawingNumber.value(s["stop-opacity"]) ?? 1)))))
      }
      guard !stops.isEmpty else { return nil }
      let radial = n.tag == "radialgradient"
      let from: CGPoint, to: CGPoint
      if radial {
        from = CGPoint(x: at("cx", 0.5, w), y: at("cy", 0.5, h))
        to = CGPoint(x: n["fx"] == nil ? from.x : at("fx", 0.5, w), y: n["fy"] == nil ? from.y : at("fy", 0.5, h))
      } else {
        from = CGPoint(x: at("x1", 0, w), y: at("y1", 0, h))
        to = CGPoint(x: at("x2", 1, w), y: at("y2", 0, h))
      }
      let made = Drawing.Gradient(radial: radial, from: from, to: to, radius: radial ? max(0, at("r", 0.5, sqrt((w * w + h * h) / 2))) : 0, inBox: inBox,
                                  transform: DrawingSVG.transform(n["gradienttransform"]) ?? .identity, stops: stops)
      gradients[id] = made
      return made
    }

    // MARK: words

    private struct Piece { var text: String; var look: Look; var dx: CGFloat; var dy: CGFloat; var x: CGFloat?; var y: CGFloat? }

    private mutating func words(_ node: DrawingNode, _ look: Look) {
      var pieces: [Piece] = []
      func number(_ n: DrawingNode, _ k: String, _ whole: CGFloat, _ size: CGFloat) -> CGFloat? {
        guard let s = n[k], let (v, rest) = DrawingNumber.read(s) else { return nil }
        return rest.hasPrefix("em") ? v * size : rest.hasPrefix("%") ? v / 100 * whole : v
      }
      func walk(_ n: DrawingNode, _ look: Look, _ me: inout Painter) {
        var at = Piece(text: "", look: look, dx: number(n, "dx", me.view.width, look.fontSize) ?? 0, dy: number(n, "dy", me.view.height, look.fontSize) ?? 0,
                       x: number(n, "x", me.view.width, look.fontSize), y: number(n, "y", me.view.height, look.fontSize))
        for c in n.children {
          switch c {
          case .text(let s):
            // Line breaks and runs of spaces are one space.
            var one = ""
            for ch in s { if ch.isWhitespace { if one.last != " " { one.append(" ") } } else { one.append(ch) } }
            at.text = one
            pieces.append(at)
            at = Piece(text: "", look: look, dx: 0, dy: 0)
          case .node(let k):
            guard k.tag != "title", k.tag != "desc" else { continue }
            if at.x != nil || at.y != nil || at.dx != 0 || at.dy != 0 { pieces.append(at); at = Piece(text: "", look: look, dx: 0, dy: 0) }
            var own = look
            me.read(k, &own)
            walk(k, own, &me)
          }
        }
      }
      walk(node, look, &self)
      // No space at the start, at the end or twice in a row.
      var space = true
      for i in pieces.indices {
        if pieces[i].x != nil { space = true }
        if space, pieces[i].text.hasPrefix(" ") { pieces[i].text.removeFirst() }
        if let last = pieces[i].text.last { space = last == " " }
      }
      if let i = pieces.lastIndex(where: { !$0.text.isEmpty }), pieces[i].text.hasSuffix(" ") { pieces[i].text.removeLast() }

      var pen = CGPoint.zero
      var chunk: [Piece] = []
      var start = CGPoint.zero
      for p in pieces {
        if p.x != nil || p.y != nil {
          if !chunk.isEmpty { pen = line(chunk, at: start); chunk = [] }
          start = CGPoint(x: p.x ?? pen.x, y: p.y ?? pen.y)
          pen = start
        }
        chunk.append(p)
      }
      if !chunk.isEmpty { _ = line(chunk, at: start) }
      let said = pieces.map { ($0.x != nil && $0.text.first != " " ? " " : "") + $0.text }.joined().trimmingCharacters(in: .whitespaces)
      if !said.isEmpty { canvas.texts.append(said) }
    }

    /// One line of words around its anchor: shrunk, not below three quarters, when it would leave the picture or the
    /// rectangle it stands in. Returns where it ends.
    private mutating func line(_ pieces: [Piece], at start: CGPoint) -> CGPoint {
      func set(_ k: CGFloat) -> (lines: [(CTLine, CGPoint)], width: CGFloat) {
        var out: [(CTLine, CGPoint)] = []
        var x: CGFloat = 0, y: CGFloat = 0
        for p in pieces {
          x += p.dx * k; y += p.dy
          guard !p.text.isEmpty else { continue }
          var color = DrawingColor.text
          switch p.look.fill {
          case .color(let c)?, .ink(let c, _)?: color = c.faded(p.look.fillOpacity)
          case .gradient(let g)?: color = g.stops.first?.color ?? .text
          case nil: color = .named(.text, opacity: 0)
          }
          let size = p.look.fontSize * k
          let made = DrawingText.line(p.text, .init(size: size * scale, weight: p.look.weight, italic: p.look.italic, mono: p.look.mono, color: color))
          out.append((made, CGPoint(x: x, y: y + Self.lift(p.look.baseline, size))))
          x += CGFloat(CTLineGetTypographicBounds(made, nil, nil, nil)) / scale
        }
        return (out, x)
      }
      var (lines, width) = set(1)
      guard !lines.isEmpty, let first = pieces.first(where: { !$0.text.isEmpty })?.look else { return CGPoint(x: start.x + width, y: start.y + pieces.reduce(0) { $0 + $1.dy }) }
      let anchor = pieces.first?.look.anchor ?? .start
      func left(_ w: CGFloat) -> CGFloat { anchor == .center ? start.x - w / 2 : anchor == .end ? start.x - w : start.x }
      var shift: CGFloat = 0
      // Only for words that stand straight (or a quarter turned) is "inside" a matter of their length.
      let t = first.place
      if abs(t.b) + abs(t.c) < 1e-6 || abs(t.a) + abs(t.d) < 1e-6, abs(t.a * t.d - t.b * t.c) > 1e-9 {
        let back = t.inverted()
        func room(_ r: CGRect) -> CGFloat {
          switch anchor {
          case .center: 2 * min(start.x - r.minX, r.maxX - start.x)
          case .end: start.x - r.minX
          default: r.maxX - start.x
          }
        }
        let page = view.applying(back)
        var free = CGFloat.infinity
        // Words that begin far outside are not asked to come in.
        if page.insetBy(dx: -20, dy: -20).contains(start) { free = max(room(page), min(width, page.width) * 0.5) }
        let middle = CGPoint(x: left(width) + width / 2, y: start.y + (lines.first?.1.y ?? 0) - first.fontSize * 0.35)
        let holder = rects.lazy.map { $0.applying(back) }
          .filter { $0.height >= first.fontSize && $0.contains(CGPoint(x: start.x, y: middle.y)) && $0.contains(CGPoint(x: min(max(middle.x, $0.minX), $0.maxX), y: middle.y)) }
          .min { $0.width * $0.height < $1.width * $1.height }
        if let holder {
          let inside = room(holder.insetBy(dx: min(6, holder.width / 4), dy: 0))
          // Twice as long as its rectangle: it only begins there.
          if width <= 2 * inside { free = min(free, inside) }
        }
        if width > free + 0.01 {
          let k = max(0.75, free / width)
          (lines, width) = set(k)
        }
        // Still out of the picture: moved in as far as it goes.
        if free < .infinity {
          let l = left(width)
          if l + width > page.maxX { shift = page.maxX - l - width }
          if l + shift < page.minX { shift = page.minX - l }
        }
      }
      let x = left(width) + shift
      let seen = CGPoint(x: x + width / 2, y: start.y + (lines.first?.1.y ?? 0) - first.fontSize * 0.35).applying(t)
      let under = fills.filter { $0.box.contains(seen) && $0.path.contains(seen.applying($0.back)) }.map(\.color)
      if !under.isEmpty { canvas.add(.ground(canvas.ground + under)) }
      defer { if !under.isEmpty { canvas.add(.ground(canvas.ground)) } }
      let scaled = abs(scale - 1) > 0.001
      if scaled {
        canvas.add(.save)
        canvas.add(.transform(CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)))
      }
      for (l, at) in lines { canvas.add(.text(l, CGPoint(x: (x + at.x) * scale, y: (start.y + at.y) * scale))) }
      if scaled { canvas.add(.restore) }
      return CGPoint(x: x + width, y: start.y + pieces.reduce(0) { $0 + $1.dy })
    }

    /// From the height a word is asked to stand at, to its baseline.
    private static func lift(_ baseline: String, _ size: CGFloat) -> CGFloat {
      switch baseline {
      case "middle", "central": size * 0.352
      case "hanging", "text-before-edge", "text-top": size * 0.72
      case "text-after-edge", "ideographic", "text-bottom": size * -0.21
      default: 0
      }
    }
  }

  // MARK: transforms

  /// "translate(10 20) rotate(45)": the first written is the outermost.
  static func transform(_ s: String?) -> CGAffineTransform? {
    guard let s, s.contains("(") else { return nil }
    var out = CGAffineTransform.identity
    for part in s.split(separator: ")").prefix(32) {
      guard let open = part.firstIndex(of: "(") else { continue }
      let name = part[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t\r")).lowercased()
      let n = DrawingNumber.list(String(part[part.index(after: open)...]), max: 6)
      guard let a = n.first else { continue }
      let t: CGAffineTransform
      switch name {
      case "translate": t = CGAffineTransform(translationX: a, y: n.count > 1 ? n[1] : 0)
      case "scale": t = CGAffineTransform(scaleX: a, y: n.count > 1 ? n[1] : a)
      case "rotate":
        let r = CGAffineTransform(rotationAngle: a * .pi / 180)
        t = n.count > 2 ? CGAffineTransform(translationX: n[1], y: n[2]).rotated(by: a * .pi / 180).translatedBy(x: -n[1], y: -n[2]) : r
      case "skewx": t = CGAffineTransform(a: 1, b: 0, c: tan(a * .pi / 180), d: 1, tx: 0, ty: 0)
      case "skewy": t = CGAffineTransform(a: 1, b: tan(a * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
      case "matrix" where n.count == 6: t = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
      default: continue
      }
      out = t.concatenating(out)
    }
    let all = [out.a, out.b, out.c, out.d, out.tx, out.ty]
    return all.allSatisfy { $0.isFinite && abs($0) < 1e9 } ? out : .identity
  }
}

extension DrawingCanvas {
  /// What its steps cover.
  var bounds: CGRect {
    var out = CGRect.null
    var stack: [CGAffineTransform] = []
    var t = CGAffineTransform.identity
    for s in steps {
      switch s {
      case .save: stack.append(t)
      case .restore: t = stack.popLast() ?? .identity
      case .transform(let m): t = m.concatenating(t)
      case .fill(let p, _, _): if !p.isEmpty { out = out.union(p.boundingBoxOfPath.applying(t)) }
      case .stroke(let p, _, let s): if !p.isEmpty { out = out.union(p.boundingBoxOfPath.insetBy(dx: -s.width / 2, dy: -s.width / 2).applying(t)) }
      case .text(let l, let at):
        var up: CGFloat = 0, down: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(l, &up, &down, nil))
        out = out.union(CGRect(x: at.x, y: at.y - up, width: w, height: up + down).applying(t))
      default: break
      }
    }
    return out
  }
}
