import CoreGraphics
import CoreText
import Foundation

/// What a drawing's layout paints, collected in order.
final class DrawingCanvas {
  var steps: [Drawing.Step] = []
  var texts: [String] = []
  var links: [Drawing.Link] = []
  /// Something a reader sees.
  private(set) var painted = false
  /// More than any drawing needs: markers on every point of every line must not fill the memory.
  static let maxSteps = 20_000
  /// What is filled behind what is painted now, from the page up.
  private(set) var ground: [DrawingColor] = []
  /// The card the next box stands in.
  var outer: DrawingLook.Outer?

  /// [paint] on top of one more fill.
  func on(_ fill: DrawingColor?, _ paint: () -> Void) {
    guard let fill else { return paint() }
    ground.append(fill)
    steps.append(.ground(ground))
    paint()
    ground.removeLast()
    steps.append(.ground(ground))
  }

  var isFull: Bool { steps.count >= Self.maxSteps }

  func add(_ step: Drawing.Step) {
    switch step {
    case .fill, .stroke, .text, .symbol: painted = true
    default: break
    }
    steps.append(step)
  }
}

/// Boxes that lay themselves out: a column, a row, a grid, things on top of each other, and in them text, icons and free
/// drawing. One unit is one point. It keeps only what reading needs (words whole, nothing outside the width), never the style.
enum DrawingLayout {
  static let maxWidth: CGFloat = 700
  static let maxHeight: CGFloat = 3000

  /// [source] laid out [width] wide; [fontScale] makes its text (not its boxes) larger or smaller, for the reader's text size.
  static func make(_ source: DrawingSource, width: CGFloat, fontScale: CGFloat = 1) -> Drawing {
    let width = min(maxWidth, max(40, width.isFinite ? width : maxWidth))
    let root = DrawingParser.parse(source.code)
    let build = DrawingBox.Build(partial: source.partial, fontScale: min(4, max(0.5, fontScale)), symbols: DrawingLook.usesSymbols(root))
    let title = source.title
    let canvas = DrawingCanvas()
    var height: CGFloat = 0
    if let box = build.root(root) {
      box.matchIcons(beside: 400, in: nil)
      height = min(maxHeight, ceil(box.height(width)))
      box.paint(CGRect(x: 0, y: 0, width: width, height: height), canvas)
    }
    if canvas.painted {
      return Drawing(size: CGSize(width: width, height: height), title: title, texts: canvas.texts, links: canvas.links, steps: canvas.steps, isEmpty: false)
    }
    // Nothing to show (yet): its title, quietly. Not while it is written, where the drawing is about to come.
    let words = DrawingCanvas()
    height = 0
    if !source.partial, !title.isEmpty {
      let text = DrawingBox(.text(DrawingBox.Words(title, DrawingText.Look(size: DrawingLook.size(15, build.fontScale), color: .muted), align: .start, lines: 0)))
      height = ceil(text.height(width))
      text.paint(CGRect(x: 0, y: 0, width: width, height: height), words)
    }
    return Drawing(size: CGSize(width: width, height: height), title: title, texts: [], links: [], steps: words.steps, isEmpty: true)
  }
}

final class DrawingBox {
  enum Align { case start, center, end, stretch, between }

  enum Length {
    case units(CGFloat)
    case percent(CGFloat)
    func of(_ whole: CGFloat) -> CGFloat {
      switch self {
      case .units(let u): u
      case .percent(let p): whole * p / 100
      }
    }
    init?(_ s: String?) {
      guard let s, let (n, rest) = DrawingNumber.read(s), n >= 0 else { return nil }
      self = rest.hasPrefix("%") ? .percent(min(100, n)) : .units(min(DrawingLayout.maxHeight, n))
    }
  }

  struct Pad {
    var top: CGFloat = 0, right: CGFloat = 0, bottom: CGFloat = 0, left: CGFloat = 0
    init() {}
    /// 1, 2 or 4 numbers, in CSS's order.
    init(_ s: String?) {
      let n = DrawingNumber.list(s, max: 4).map { min(200, max(0, $0)) }
      guard let a = n.first else { return }
      top = a
      right = n.count > 1 ? n[1] : a
      bottom = n.count > 2 ? n[2] : top
      left = n.count > 3 ? n[3] : right
    }
  }

  indirect enum Kind {
    case col
    case row
    case grid(Int)
    case stack
    case text(Words)
    case icon(Icon)
    case svg(DrawingSVG)
  }

  struct Icon {
    let art: DrawingNode
    /// The system's own, when the drawing's icons are its symbols.
    let symbol: String?
    let written: CGFloat
    /// At the reader's text size.
    let size: CGFloat
    let color: DrawingColor
  }

  let kind: Kind
  var children: [DrawingBox] = []
  var w: Length?
  var h: Length?
  var grow: CGFloat = 0
  var pad = Pad()
  var gap: CGFloat = 0
  /// As written; nil when it was not.
  var radius: CGFloat?
  /// Of the text beside an icon.
  private var weight: CGFloat = 400
  /// What an icon in a small badge of a fixed size grows to at the most, however large the text is.
  private var largest = CGFloat.infinity
  var fill: DrawingColor?
  var stroke: DrawingColor?
  var strokeWidth: CGFloat = 1
  var opacity: CGFloat = 1
  var align: Align?
  var justify: Align = .start

  private var heights: [CGFloat: CGFloat] = [:]

  init(_ kind: Kind) { self.kind = kind }

  // MARK: from markup

  struct Build {
    let partial: Bool
    let fontScale: CGFloat
    let symbols: Bool

    /// What already stands in the chat must not move: what the rest of the text could still shift waits for its end.
    private func waits(_ node: DrawingNode) -> Bool { partial && !node.closed }

    func root(_ node: DrawingNode) -> DrawingBox? {
      let box = DrawingBox(.col)
      box.gap = 12
      box.children = content(node, centred: false)
      return box.children.isEmpty ? nil : box
    }

    private static let boxes: Set<String> = ["col", "box", "row", "grid", "stack", "text", "icon", "svg"]
    /// Never content of a box: what a drawing is called, and parts of pictures standing outside one.
    private static let silent: Set<String> = ["title", "desc", "metadata", "head", "defs", "image", "img"]

    /// Parts of a sentence; any other element is a text of its own.
    private static let inline: Set<String> = ["a", "b", "strong", "i", "em", "u", "s", "del", "code", "kbd", "span", "tspan", "small", "big", "sub", "sup", "mark", "font"]

    private func holdsBoxes(_ node: DrawingNode) -> Bool { node.nodes.contains { !Self.inline.contains($0.tag) && $0.tag != "br" || holdsBoxes($0) } }

    /// A box's content: its boxes, and the words between them as texts. An element nobody knows is its content.
    private func content(_ node: DrawingNode, centred: Bool) -> [DrawingBox] {
      var out: [DrawingBox] = []
      var words = ""
      func flush(ended: Bool) {
        defer { words = "" }
        if !ended, centred { return }
        let s = ended ? words : DrawingText.settled(words)
        if let box = text(DrawingNode(tag: "text"), s, align: nil, centred: centred) { out.append(box) }
      }
      func walk(_ n: DrawingNode) {
        for c in n.children {
          switch c {
          case .text(let s): words += s
          case .node(let k):
            if k.tag == "br" { words += "\u{2028}"; continue }
            if Self.silent.contains(k.tag) { continue }
            if Self.boxes.contains(k.tag) {
              flush(ended: true)
              if let box = box(k, centred: centred) { out.append(box) }
            } else if holdsBoxes(k) {
              flush(ended: true)
              walk(k)
              flush(ended: !waits(k))
            } else if Self.inline.contains(k.tag) {
              words += k.words
            } else {
              flush(ended: true)
              words = k.words
              flush(ended: !waits(k))
            }
          }
        }
      }
      walk(node)
      flush(ended: !partial || node.closed && !node.tag.isEmpty)
      return out
    }

    private func box(_ node: DrawingNode, centred: Bool) -> DrawingBox? {
      let align = Self.align(node["align"])
      let open = waits(node)
      let box: DrawingBox
      switch node.tag {
      case "text":
        let inherits = align ?? (centred ? .center : nil)
        if open, inherits == .center || inherits == .end { return nil }
        guard let made = text(node, open ? DrawingText.settled(node.words) : node.words, align: inherits, centred: centred) else { return nil }
        box = made
      case "icon":
        guard let name = node["name"], let art = DrawingIcons.icon(name) else { return nil }
        let size = min(400, max(8, DrawingNumber.value(node["size"]) ?? DrawingNumber.value(node["w"]) ?? DrawingNumber.value(node["h"]) ?? 22))
        box = DrawingBox(.icon(Icon(art: art, symbol: symbols ? DrawingLook.symbol(name) : nil, written: size, size: DrawingLook.size(size, fontScale),
                                    color: DrawingColor.parse(node["color"] ?? node["stroke"] ?? "text") ?? .text)))
        apply(node, to: box)
        box.stroke = nil; box.w = nil; box.h = nil
        return box
      case "svg":
        guard let svg = DrawingSVG(node, partial: open) else { return nil }
        box = DrawingBox(.svg(svg))
      case "row", "stack":
        // Each new child moves the ones before it.
        if open { return nil }
        box = DrawingBox(node.tag == "row" ? .row : .stack)
        box.children = content(node, centred: false)
      case "grid":
        let cols = min(12, max(1, Int(DrawingNumber.value(node["cols"]) ?? 2)))
        box = DrawingBox(.grid(cols))
        box.children = content(node, centred: false)
        // A row of cells is as high as its highest: it shows when it is whole.
        if open {
          if case .node(let last)? = node.children.last, waits(last), !box.children.isEmpty { box.children.removeLast() }
          box.children.removeLast(box.children.count % cols)
        }
      default:
        if open, centred || Self.align(node["justify"]) ?? .start != .start && node["h"] != nil { return nil }
        box = DrawingBox(.col)
        box.children = content(node, centred: align == .center || align == .end)
      }
      apply(node, to: box)
      box.align = align
      if let j = Self.align(node["justify"]) { box.justify = j; box.givesJustify = true }
      switch box.kind {
      case .col, .row, .grid, .stack:
        // An empty box is a bar, a dot or a spacer when it has a size, and nothing otherwise.
        if box.children.isEmpty, open || (box.w == nil && box.h == nil && box.grow == 0) { return nil }
      default: break
      }
      return box
    }

    private func text(_ node: DrawingNode, _ words: String, align: Align?, centred: Bool) -> DrawingBox? {
      let size = min(44, max(12, DrawingNumber.value(node["size"]) ?? 15))
      let look = DrawingText.Look(size: DrawingLook.size(size, fontScale), weight: DrawingText.weight(node["weight"]),
                                  color: DrawingColor.parse(node["color"] ?? "text") ?? .text)
      let lines = min(200, max(0, Int(DrawingNumber.value(node["lines"]) ?? 0)))
      let text = Words(words, look, align: align ?? (centred ? .center : .start), lines: lines)
      guard !text.paragraphs.isEmpty else { return nil }
      return DrawingBox(.text(text))
    }

    private func apply(_ node: DrawingNode, to box: DrawingBox) {
      box.w = Length(node["w"])
      box.h = Length(node["h"])
      if let g = node["grow"] { box.grow = min(100, max(0, DrawingNumber.value(g) ?? 1)) }
      box.pad = Pad(node["pad"])
      box.gap = min(200, max(0, DrawingNumber.value(node["gap"]) ?? 0))
      box.radius = DrawingNumber.value(node["r"]).map { min(2000, max(0, $0)) }
      box.fill = node["fill"].flatMap { DrawingColor.parse($0) }.map { DrawingLook.fill($0, holds: !box.children.isEmpty) }
      box.stroke = node["stroke"].flatMap { DrawingColor.parse($0) }
      box.strokeWidth = min(40, max(0, DrawingNumber.value(node["stroke-width"]) ?? 1))
      box.opacity = min(1, max(0, DrawingNumber.value(node["opacity"]) ?? 1))
    }

    static func align(_ s: String?) -> Align? {
      switch s?.trimmingCharacters(in: .whitespaces).lowercased() {
      case "start", "left", "top": .start
      case "center", "middle": .center
      case "end", "right", "bottom": .end
      case "stretch": .stretch
      case "between", "space-between": .between
      default: nil
      }
    }
  }

  // MARK: text

  final class Words {
    let raw: String
    let look: DrawingText.Look
    let align: Align
    let limit: Int
    let paragraphs: [DrawingText.Paragraph]
    private var smaller: [CGFloat: [DrawingText.Paragraph]] = [:]
    private var laid: [CGFloat: Lines] = [:]

    struct Lines {
      struct Line { var paragraph: DrawingText.Paragraph; var range: CFRange; var y: CGFloat; var first: Bool; var cut: Bool }
      var lines: [Line] = []
      var size: CGFloat
      var height: CGFloat
    }

    init(_ raw: String, _ look: DrawingText.Look, align: Align, lines: Int) {
      self.raw = raw; self.look = look; self.align = align; limit = lines
      paragraphs = DrawingText.paragraphs(raw, look)
    }

    lazy var longest: CGFloat = paragraphs.reduce(0) { max($0, $1.longest) }
    lazy var natural: CGFloat = paragraphs.reduce(0) { max($0, $1.natural) }

    /// Room it reads well in: its longest word, and for more than two lines 120 units.
    lazy var least: CGFloat = {
      let wide: CGFloat = 120
      if longest >= wide || limit == 1 || limit == 2 { return longest }
      func count(_ w: CGFloat) -> Int { paragraphs.reduce(0) { $0 + $1.lines(w).count } }
      if natural <= longest + 1 || count(longest) <= max(2, paragraphs.count) { return longest }
      if count(wide) > 2 { return wide }
      var low = longest, high = wide
      while high - low > 2 { let m = (low + high) / 2; if count(m) <= 2 { high = m } else { low = m } }
      return min(natural, ceil(high))
    }()

    func lines(_ width: CGFloat) -> Lines {
      if let hit = laid[width] { return hit }
      var list = paragraphs
      var size = look.size
      // A word wider than the whole drawing: smaller first, broken only if that is not enough.
      if longest > width + 0.5 {
        let k = max(0.75, floor(width / longest * 100) / 100)
        size = look.size * k
        if let made = smaller[k] { list = made } else {
          var l = look
          l.size = size
          list = DrawingText.paragraphs(raw, l)
          smaller[k] = list
        }
      }
      let step = DrawingText.lineHeight(size)
      var out = Lines(size: size, height: 0)
      var y: CGFloat = 0
      fill: for (i, p) in list.enumerated() {
        if i > 0 { y += p.above }
        let ranges = p.lines(width, force: true)
        for (j, r) in ranges.enumerated() {
          let full = limit > 0 && out.lines.count == limit - 1
          let more = j + 1 < ranges.count || i + 1 < list.count
          out.lines.append(.init(paragraph: p, range: full && more ? CFRange(location: r.location, length: p.string.length - r.location) : r, y: y, first: j == 0, cut: full && more))
          y += step
          if full || y > DrawingLayout.maxHeight { break fill }
        }
      }
      out.height = y
      laid[width] = out
      return out
    }

    func paint(_ rect: CGRect, _ canvas: DrawingCanvas) {
      let all = lines(rect.width)
      let step = DrawingText.lineHeight(all.size)
      let font = DrawingLook.font(.init(size: all.size, weight: look.weight))
      let down = (step - CTFontGetAscent(font) - CTFontGetDescent(font)) / 2 + CTFontGetAscent(font)
      for l in all.lines {
        guard !canvas.isFull else { return }
        var line = l.paragraph.line(l.range)
        let room = rect.width - l.paragraph.indent
        if l.cut {
          let dots = DrawingText.line("…", DrawingText.Look(size: all.size, weight: look.weight, color: look.color))
          // Cut even when the last line would fit: something follows it.
          let short = min(room, DrawingText.width(line) - 0.5)
          line = CTLineCreateTruncatedLine(line, Double(max(DrawingText.width(dots) + 1, short)), .end, dots) ?? line
        }
        let width = DrawingText.width(line)
        var x = rect.minX + l.paragraph.indent
        switch align {
        case .center: x += max(0, (room - width) / 2)
        case .end: x += max(0, room - width)
        default: break
        }
        let y = rect.minY + l.y
        let baseline = y + down
        if l.first, let marker = l.paragraph.marker {
          canvas.add(.text(marker, CGPoint(x: x - l.paragraph.indent, y: baseline)))
        }
        for (range, mark) in l.paragraph.marks {
          let from = max(range.location, l.range.location), to = min(NSMaxRange(range), l.range.location + l.range.length)
          guard from < to else { continue }
          let a = x + CTLineGetOffsetForStringIndex(line, from, nil), b = min(x + width, x + CTLineGetOffsetForStringIndex(line, to, nil))
          guard b > a else { continue }
          switch mark {
          case .code:
            let box = CGRect(x: a - 2, y: y + step * 0.1, width: b - a + 4, height: step * 0.84)
            canvas.add(.fill(DrawingLook.box(box, 4), .color(DrawingLook.code), evenOdd: false))
          case .strike:
            canvas.add(.fill(CGPath(rect: CGRect(x: a, y: baseline - all.size * 0.28, width: b - a, height: max(1, all.size / 15)), transform: nil), .ink(look.color, .words), evenOdd: false))
          case .link(let url):
            canvas.links.append(.init(rect: CGRect(x: a, y: y, width: b - a, height: step), url: url))
          }
        }
        canvas.add(.text(line, CGPoint(x: x, y: baseline)))
      }
      let said = paragraphs.map { $0.string.string.replacingOccurrences(of: "\u{2028}", with: " ").replacingOccurrences(of: "\u{A0}", with: " ") }.joined(separator: " ")
      if !said.isEmpty { canvas.texts.append(said) }
    }
  }

  // MARK: widths

  private var sides: CGFloat { pad.left + pad.right }

  /// The least it reads well in, and what it takes when it may (both with its padding).
  private(set) lazy var least: CGFloat = {
    let inner: CGFloat
    switch kind {
    case .text(let t): inner = t.least
    case .icon(let i): inner = min(i.size, largest)
    case .svg(let s): inner = s.least
    case .col, .stack, .grid: inner = children.reduce(0) { max($0, $1.least) }
    case .row:
      let one = children.reduce(0) { max($0, $1.least) }
      inner = isList ? one : children.reduce(gaps(children.count)) { $0 + $1.least }
    }
    if case .units(let u)? = w {
      if children.isEmpty { return max(inner + sides, min(u, 40)) }
      // A small ring with a number in it keeps its size: the words beside it go under it instead.
      if case .stack = kind { return max(inner + sides, min(u, 160)) }
    }
    return inner + sides
  }()

  private(set) lazy var natural: CGFloat = {
    let inner: CGFloat
    switch kind {
    case .text(let t): inner = t.natural
    case .icon(let i): inner = min(i.size, largest)
    case .svg(let s): inner = s.size.width
    case .col, .stack: inner = children.reduce(0) { max($0, $1.natural) }
    case .row: inner = children.reduce(gaps(children.count)) { $0 + $1.natural }
    case .grid(let n): inner = children.reduce(0) { max($0, $1.natural) } * CGFloat(n) + gaps(n)
    }
    if case .units(let u)? = w { return max(u, least) }
    return inner + sides
  }()

  /// The widest it is drawn (a picture does not grow without end; everything else takes what it gets).
  private lazy var most: CGFloat = if case .svg(let s) = kind { s.most(asked: h) + sides } else { .infinity }

  private func gaps(_ n: Int) -> CGFloat { gap * CGFloat(max(0, n - 1)) }

  /// Several of the same thing side by side (chips, a legend): they go on in the next line rather than get narrow.
  private lazy var isList: Bool = {
    guard children.count > 2, !children.contains(where: { $0.grow > 0 || $0.w != nil || $0.isPicture }) else { return false }
    func same(_ b: DrawingBox) -> Int {
      switch b.kind { case .col: 0; case .row: 1; case .grid: 2; case .stack: 3; case .text: 4; case .icon: 5; case .svg: 6 }
    }
    return children.allSatisfy { same($0) == same(children[0]) }
  }()

  private var isPicture: Bool { if case .svg = kind { true } else { false } }
  private var isCard: Bool { fill != nil || stroke != nil }

  /// The width a child takes in a box [room] wide that does not stretch it.
  private func width(in room: CGFloat, stretched: Bool) -> CGFloat {
    if let w { return min(room, max(w.of(room), least)) }
    if stretched { return room }
    if isPicture { return min(room, most) }
    return min(room, ceil(natural))
  }

  // MARK: heights

  /// Its padding at this width: it gives way before the words do.
  private func inner(_ width: CGFloat) -> (left: CGFloat, width: CGFloat) {
    guard sides > 0 else { return (0, width) }
    let content = least - sides
    let k = min(1, max(0.25, (width - content) / sides))
    let left = pad.left * k, right = pad.right * k
    return (left, max(1, width - left - right))
  }

  func height(_ width: CGFloat) -> CGFloat {
    if let hit = heights[width] { return hit }
    let room = inner(width).width
    let content: CGFloat
    switch kind {
    case .text(let t): content = t.lines(room).height
    case .icon(let i): content = min(i.size, largest)
    case .svg(let s): content = s.height(width: min(room, s.most(asked: h)), asked: h)
    case .col:
      content = children.reduce(gaps(children.count)) { $0 + $1.height($1.width(in: room, stretched: stretches)) }
    case .row:
      let lines = rows(room)
      content = lines.reduce(gaps(lines.count)) { $0 + $1.height }
    case .grid:
      let lines = cells(room)
      content = lines.reduce(gaps(lines.count)) { $0 + $1.height }
    case .stack:
      content = children.reduce(0) { max($0, $1.height($1.width(in: room, stretched: align == .stretch))) }
    }
    var out = content + pad.top + pad.bottom
    if case .units(let u)? = h, !isPicture { out = max(out, u) }
    out = min(DrawingLayout.maxHeight, out)
    heights[width] = out
    return out
  }

  private var stretches: Bool { align == nil || align == .stretch || align == .between }

  private struct Line { var items: [(box: DrawingBox, x: CGFloat, width: CGFloat)]; var height: CGFloat }

  /// A row's children in as many lines as they need, each with its width.
  private func rows(_ room: CGFloat) -> [Line] {
    var lines: [[DrawingBox]] = [[]]
    var used: CGFloat = 0
    for c in children {
      let need = min(room, isList ? ceil(c.natural) : c.w.map { min($0.of(room), max(c.least, 0)) } ?? c.least)
      let asked = max(need, c.least)
      if !lines[lines.count - 1].isEmpty, used + gap + asked > room + 0.5 { lines.append([]); used = 0 }
      used += (lines[lines.count - 1].isEmpty ? 0 : gap) + asked
      lines[lines.count - 1].append(c)
    }
    return lines.filter { !$0.isEmpty }.map { boxes in
      let widths = Self.share(boxes, room - gaps(boxes.count), whole: room)
      let used = widths.reduce(gaps(boxes.count), +)
      let free = max(0, room - used)
      var x: CGFloat = 0
      var between: CGFloat = 0
      switch justify {
      case .center: x = free / 2
      case .end: x = free
      case .between: between = boxes.count > 1 ? free / CGFloat(boxes.count - 1) : 0
      default: break
      }
      var items: [(box: DrawingBox, x: CGFloat, width: CGFloat)] = []
      var height: CGFloat = 0
      for (b, w) in zip(boxes, widths) {
        items.append((b, x, w))
        x += w + gap + between
        height = max(height, b.height(w))
      }
      return Line(items: items, height: height)
    }
  }

  /// [room] shared between a line's boxes: each its own width, those that grow what is left, all narrower together
  /// when it is too little, none under its least.
  private static func share(_ boxes: [DrawingBox], _ room: CGFloat, whole: CGFloat) -> [CGFloat] {
    var out = boxes.map { b -> CGFloat in
      if b.grow > 0, b.w == nil { return min(room, b.least) }
      if let w = b.w { return min(room, max(w.of(whole), b.least)) }
      return min(room, ceil(b.natural))
    }
    let total = out.reduce(0, +)
    if total > room + 0.01 {
      // Each gives of what it has over its least, the widest the most.
      let spare = zip(boxes, out).map { max(0, $1 - min($1, $0.least)) }
      let over = total - room, all = spare.reduce(0, +)
      if all >= over {
        for i in out.indices { out[i] -= over * spare[i] / all }
      } else {
        for i in out.indices { out[i] = (out[i] - spare[i]) * (room / max(1, total - all)) }
      }
      return out
    }
    // A picture fills what nobody else asked for.
    let pictures = !boxes.contains { $0.grow > 0 }
    func part(_ b: DrawingBox) -> CGFloat { b.grow > 0 ? b.grow : pictures && b.isPicture && b.w == nil ? 1 : 0 }
    var open = boxes.indices.filter { part(boxes[$0]) > 0 }
    guard !open.isEmpty else { return out }
    if pictures {
      // In equal parts, and what one of them has no use for goes to the others.
      var free = room - total
      open.sort { boxes[$0].most - out[$0] < boxes[$1].most - out[$1] }
      for (n, i) in open.enumerated() {
        let more = min(free / CGFloat(open.count - n), max(0, boxes[i].most - out[i]))
        out[i] += more
        free -= more
      }
      return out
    }
    // Equal parts, except for those that need more.
    var left = room - boxes.indices.filter { part(boxes[$0]) == 0 }.reduce(0) { $0 + out[$1] }
    while true {
      let parts = open.reduce(0) { $0 + part(boxes[$1]) }
      let unit = left / parts
      let held = open.filter { out[$0] > unit * part(boxes[$0]) + 0.01 }
      if held.isEmpty || held.count == open.count { for i in open where held.isEmpty { out[i] = unit * part(boxes[i]) }; break }
      for i in held { left -= out[i] }
      open.removeAll { held.contains($0) }
    }
    return out
  }

  /// A grid's cells: as many columns as every cell still reads well in.
  private func cells(_ room: CGFloat) -> [Line] {
    guard case .grid(let asked) = kind, !children.isEmpty else { return [] }
    let need = children.reduce(0) { max($0, $1.least) }
    var n = asked
    while n > 1, (room - gaps(n)) / CGFloat(n) + 0.5 < need { n -= 1 }
    // Four as two and two, not three and one.
    if n < asked, n > 2, children.count % n == 1 { n -= 1 }
    let width = max(1, (room - gaps(n)) / CGFloat(n))
    return stride(from: 0, to: children.count, by: n).map { start in
      let line = children[start..<min(children.count, start + n)]
      return Line(items: line.enumerated().map { ($1, CGFloat($0) * (width + gap), width) }, height: line.reduce(0) { max($0, $1.height(width)) })
    }
  }

  // MARK: painting

  /// Paints it filling [rect] (at least as high as it needs).
  func paint(_ rect: CGRect, _ canvas: DrawingCanvas) {
    guard !canvas.isFull, rect.minY < DrawingLayout.maxHeight, opacity > 0 else { return }
    if opacity < 1 { canvas.add(.beginGroup(opacity)) }
    defer { if opacity < 1 { canvas.add(.endGroup) } }
    let edge = isTile ? DrawingLook.tileCorner(rect.width, asked: radius) : DrawingLook.corner(radius, rect.size, in: canvas.outer)
    if let fill, rect.width > 0, rect.height > 0 { canvas.add(.fill(DrawingLook.box(rect, edge), .color(fill), evenOdd: false)) }
    if let stroke, strokeWidth > 0, rect.width > strokeWidth, rect.height > strokeWidth {
      let line = rect.insetBy(dx: strokeWidth / 2, dy: strokeWidth / 2)
      canvas.add(.stroke(DrawingLook.box(line, max(0, edge - strokeWidth / 2)), .color(stroke), .init(width: strokeWidth)))
    }
    let outer = canvas.outer
    defer { canvas.outer = outer }
    let least = min(pad.top, pad.right, pad.bottom, pad.left)
    if isCard { canvas.outer = .init(corner: edge, pad: least) } else { canvas.outer?.pad += least }
    canvas.on(fill) { paintContent(rect, canvas) }
  }

  /// A small square with an icon and nothing else in it.
  private var isTile: Bool {
    guard fill != nil, children.count == 1, case .icon = children[0].kind, case .units(let a)? = w, case .units(let b)? = h else { return false }
    return a == b && a <= DrawingLook.maxTile
  }

  private func paintContent(_ rect: CGRect, _ canvas: DrawingCanvas) {
    let (left, width) = inner(rect.width)
    let room = CGRect(x: rect.minX + left, y: rect.minY + pad.top, width: width, height: max(0, rect.height - pad.top - pad.bottom))
    switch kind {
    case .text(let t):
      let free = max(0, room.height - t.lines(width).height)
      t.paint(room.offsetBy(dx: 0, dy: justify == .center ? free / 2 : justify == .end ? free : 0), canvas)
    case .icon(let i):
      // On a soft container of its own hue a sign is as clear as the words there.
      let ink: DrawingLook.Ink = if case .soft(let hue)? = canvas.ground.last, case .named(hue, _) = i.color { .words } else { .sign }
      let size = min(i.size, largest)
      let box = CGRect(x: room.minX + Self.start(align ?? .start, max(0, room.width - size)), y: room.minY, width: size, height: size)
      let art = DrawingCanvas()
      DrawingSVG.icon(i.art, .ink(i.color, ink), line: DrawingLook.line(weight), in: box, art)
      if let symbol = i.symbol { canvas.add(.symbol(.init(name: symbol, rect: box, weight: weight, color: i.color, ink: ink, art: art.steps))) }
      else { art.steps.forEach(canvas.add) }
    case .svg(let s):
      // In the middle of its card, else from the left like the text.
      let side: Align = switch align { case .start?, .center?, .end?: align!; default: canvas.outer == nil ? .start : .center }
      let drawn = min(width, s.most(asked: h))
      s.paint(CGRect(x: room.minX + Self.start(side, width - drawn), y: room.minY, width: drawn, height: s.height(width: drawn, asked: h)), canvas)
    case .col: paintColumn(room, canvas)
    case .row:
      let lines = rows(width)
      let free = max(0, room.height - lines.reduce(gaps(lines.count)) { $0 + $1.height })
      var y = room.minY
      for line in lines {
        // One line takes the height the row was given.
        let high = lines.count == 1 ? line.height + free : line.height
        for (b, x, w) in line.items {
          let own = b.height(w)
          // Cards side by side end at the same line, and an empty box there is a bar as high as the row.
          let fills = align == .stretch || (align == nil && b.isCard && b.grow > 0) || (b.children.isEmpty && b.isContainer && b.h == nil)
          let asked = b.percentHeight(of: high) ?? (fills ? high : own)
          let height = min(high, max(own, asked))
          b.paint(CGRect(x: room.minX + x, y: y + (fills ? 0 : Self.start(align ?? .start, high - height)), width: w, height: height), canvas)
        }
        y += high + gap
      }
    case .grid:
      let lines = cells(width)
      let free = max(0, room.height - lines.reduce(gaps(lines.count)) { $0 + $1.height }) / CGFloat(max(1, lines.count))
      var y = room.minY
      for line in lines {
        let high = line.height + free
        for (b, x, w) in line.items {
          let own = b.height(w)
          let down = b.isContainer || b.isCard ? 0 : Self.start(align ?? .start, high - own)
          b.paint(CGRect(x: room.minX + x, y: y + down, width: w, height: down > 0 ? own : high), canvas)
        }
        y += high + gap
      }
    case .stack:
      // What lies over a picture goes where the picture goes.
      let pictured = canvas.outer == nil && align == nil && children.contains(where: \.isPicture)
      let width = pictured ? children.reduce(0) { max($0, $1.width(in: width, stretched: false)) } : width
      for b in children {
        let w = b.width(in: width, stretched: align == .stretch)
        let own = min(max(room.height, 0), b.percentHeight(of: room.height) ?? b.height(w))
        b.paint(CGRect(x: room.minX + Self.start(align ?? .center, width - w),
                       y: room.minY + Self.start(justify == .start && !givesJustify ? .center : justify, room.height - own), width: w, height: own), canvas)
      }
    }
  }

  /// Every icon as heavy as the text it stands beside: the first of its box, or of the one around that.
  func matchIcons(beside around: CGFloat, in badge: CGFloat?) {
    if case .icon(let i) = kind {
      weight = around
      if let badge { largest = max(i.written, DrawingLook.inBadge * badge) }
      return
    }
    guard !children.isEmpty else { return }
    let badge: CGFloat? = if case .units(let u)? = w { u <= DrawingLook.maxTile ? u : nil } else { badge }
    let own = children.lazy.compactMap(\.textWeight).first ?? around
    for c in children { c.matchIcons(beside: own, in: badge) }
  }

  private var textWeight: CGFloat? {
    if case .text(let t) = kind { return t.look.weight }
    return children.lazy.compactMap(\.textWeight).first
  }

  /// A stack's children stand in its middle unless it says where.
  var givesJustify = false

  private func paintColumn(_ room: CGRect, _ canvas: DrawingCanvas) {
    let items = children.map { b -> (box: DrawingBox, width: CGFloat, height: CGFloat) in
      let w = b.width(in: room.width, stretched: stretches)
      return (b, w, b.height(w))
    }
    var free = max(0, room.height - items.reduce(gaps(items.count)) { $0 + $1.height })
    let parts = children.reduce(0) { $0 + $1.grow }
    var y = room.minY
    var between: CGFloat = 0
    if parts == 0 {
      switch justify {
      case .center: y += free / 2
      case .end: y += free
      case .between: between = items.count > 1 ? free / CGFloat(items.count - 1) : 0
      default: break
      }
      free = 0
    }
    for (b, w, own) in items {
      let high = own + (parts > 0 ? free * b.grow / parts : 0)
      let x = Self.start(stretches ? .start : align ?? .start, room.width - w)
      b.paint(CGRect(x: room.minX + x, y: y, width: w, height: high), canvas)
      y += high + gap + between
    }
  }

  private var isContainer: Bool {
    switch kind { case .col, .row, .grid, .stack: true; default: false }
  }

  private func percentHeight(of whole: CGFloat) -> CGFloat? {
    if case .percent(let p)? = h { whole * p / 100 } else { nil }
  }

  private static func start(_ a: Align, _ free: CGFloat) -> CGFloat {
    switch a {
    case .center: max(0, free) / 2
    case .end: max(0, free)
    default: 0
    }
  }
}
