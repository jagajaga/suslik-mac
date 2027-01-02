import CoreGraphics
import Foundation

/// SVG's path data and its simple shapes as Core Graphics paths. Every number is finite and clamped (DrawingNumber), and
/// data that stops making sense ends the path there, as browsers do.
enum DrawingPath {
  static func parse(_ data: String) -> CGPath {
    let path = CGMutablePath()
    var scan = NumberScanner(data)
    var command: UInt8 = 0
    var point = CGPoint.zero, start = CGPoint.zero
    /// The last control point, for the smooth curves, and which kind of curve it belongs to.
    var control: (point: CGPoint, kind: UInt8)?

    func number() -> CGFloat? { scan.number().flatMap(DrawingNumber.clamp) }
    func pair(_ relative: Bool) -> CGPoint? {
      guard let x = number(), let y = number() else { return nil }
      return bounded(relative ? CGPoint(x: point.x + x, y: point.y + y) : CGPoint(x: x, y: y))
    }
    func bounded(_ p: CGPoint) -> CGPoint {
      CGPoint(x: min(DrawingNumber.limit, max(-DrawingNumber.limit, p.x)), y: min(DrawingNumber.limit, max(-DrawingNumber.limit, p.y)))
    }
    func mirrored(_ kind: UInt8) -> CGPoint {
      guard let control, control.kind == kind else { return point }
      return CGPoint(x: 2 * point.x - control.point.x, y: 2 * point.y - control.point.y)
    }

    while !scan.atEnd {
      if let l = scan.letter() { command = l } else if command == 0 || command | 0x20 == UInt8(ascii: "z") { return path }
      if scan.atEnd, command | 0x20 != UInt8(ascii: "z") { return path }
      let relative = command & 0x20 != 0
      let kind = command | 0x20
      if kind != UInt8(ascii: "m"), path.isEmpty { return path }
      switch kind {
      case UInt8(ascii: "m"):
        guard let p = pair(relative) else { return path }
        path.move(to: p)
        point = p; start = p; control = nil
        // More pairs after a move are lines.
        command = relative ? UInt8(ascii: "l") : UInt8(ascii: "L")
      case UInt8(ascii: "l"):
        guard let p = pair(relative) else { return path }
        path.addLine(to: p)
        point = p; control = nil
      case UInt8(ascii: "h"):
        guard let x = number() else { return path }
        point = bounded(CGPoint(x: relative ? point.x + x : x, y: point.y)); control = nil
        path.addLine(to: point)
      case UInt8(ascii: "v"):
        guard let y = number() else { return path }
        point = bounded(CGPoint(x: point.x, y: relative ? point.y + y : y)); control = nil
        path.addLine(to: point)
      case UInt8(ascii: "c"):
        guard let a = pair(relative), let b = pair(relative), let p = pair(relative) else { return path }
        path.addCurve(to: p, control1: a, control2: b)
        point = p; control = (b, UInt8(ascii: "c"))
      case UInt8(ascii: "s"):
        let a = mirrored(UInt8(ascii: "c"))
        guard let b = pair(relative), let p = pair(relative) else { return path }
        path.addCurve(to: p, control1: a, control2: b)
        point = p; control = (b, UInt8(ascii: "c"))
      case UInt8(ascii: "q"):
        guard let a = pair(relative), let p = pair(relative) else { return path }
        path.addQuadCurve(to: p, control: a)
        point = p; control = (a, UInt8(ascii: "q"))
      case UInt8(ascii: "t"):
        let a = mirrored(UInt8(ascii: "q"))
        guard let p = pair(relative) else { return path }
        path.addQuadCurve(to: p, control: a)
        point = p; control = (a, UInt8(ascii: "q"))
      case UInt8(ascii: "a"):
        guard let rx = number(), let ry = number(), let turn = number(), let large = scan.flag(), let sweep = scan.flag(), let p = pair(relative) else { return path }
        arc(path, from: point, to: p, rx: abs(rx), ry: abs(ry), turn: turn * .pi / 180, large: large, sweep: sweep)
        point = p; control = nil
      case UInt8(ascii: "z"):
        path.closeSubpath()
        point = start; control = nil
      default:
        return path
      }
    }
    return path
  }

  /// An arc given by its ends as cubic curves (SVG 1.1, F.6.5 and F.6.6).
  private static func arc(_ path: CGMutablePath, from a: CGPoint, to b: CGPoint, rx: CGFloat, ry: CGFloat, turn: CGFloat, large: Bool, sweep: Bool) {
    guard a != b else { return }
    guard rx > 1e-6, ry > 1e-6 else { path.addLine(to: b); return }
    let c = cos(turn), s = sin(turn)
    let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
    let x = c * dx + s * dy, y = -s * dx + c * dy
    let grow = max(1, sqrt(x * x / (rx * rx) + y * y / (ry * ry)))
    let rx = rx * grow, ry = ry * grow
    let below = rx * rx * y * y + ry * ry * x * x
    var k = below > 0 ? sqrt(max(0, (rx * rx * ry * ry - below) / below)) : 0
    if large == sweep { k = -k }
    let cx = k * rx * y / ry, cy = -k * ry * x / rx
    let from = atan2((y - cy) / ry, (x - cx) / rx)
    var by = atan2((-y - cy) / ry, (-x - cx) / rx) - from
    if sweep, by < 0 { by += 2 * .pi }
    if !sweep, by > 0 { by -= 2 * .pi }
    guard from.isFinite, by.isFinite else { path.addLine(to: b); return }
    let middle = CGPoint(x: c * cx - s * cy + (a.x + b.x) / 2, y: s * cx + c * cy + (a.y + b.y) / 2)
    func on(_ u: CGFloat, _ v: CGFloat) -> CGPoint { CGPoint(x: middle.x + c * rx * u - s * ry * v, y: middle.y + s * rx * u + c * ry * v) }
    let pieces = max(1, Int(ceil(abs(by) / (.pi / 2) - 1e-9)))
    let step = by / CGFloat(pieces)
    let h = 4 / 3 * tan(step / 4)
    for i in 0..<pieces {
      let t0 = from + CGFloat(i) * step, t1 = t0 + step
      path.addCurve(to: i == pieces - 1 ? b : on(cos(t1), sin(t1)), control1: on(cos(t0) - h * sin(t0), sin(t0) + h * cos(t0)),
                    control2: on(cos(t1) + h * sin(t1), sin(t1) - h * cos(t1)))
    }
  }

  /// A rectangle with corners no rounder than it allows (Core Graphics stops the app on rounder ones).
  static func rounded(_ r: CGRect, _ rx: CGFloat, _ ry: CGFloat) -> CGPath {
    let r = r.standardized
    guard r.width > 0, r.height > 0 else { return CGPath(rect: r, transform: nil) }
    let rx = min(max(0, rx), r.width / 2 * 0.9999), ry = min(max(0, ry), r.height / 2 * 0.9999)
    guard rx > 0, ry > 0 else { return CGPath(rect: r, transform: nil) }
    return CGPath(roundedRect: r, cornerWidth: rx, cornerHeight: ry, transform: nil)
  }

  static func points(_ list: [CGFloat], closed: Bool) -> CGPath {
    let path = CGMutablePath()
    guard list.count >= 4 else { return path }
    path.move(to: CGPoint(x: list[0], y: list[1]))
    var i = 2
    while i + 1 < list.count { path.addLine(to: CGPoint(x: list[i], y: list[i + 1])); i += 2 }
    if closed { path.closeSubpath() }
    return path
  }

  /// Where markers go: each vertex of [path] with the direction the line comes in and goes out (nil at the ends).
  struct Vertex { var point: CGPoint; var into: CGVector?; var out: CGVector? }

  static func vertices(_ path: CGPath, max: Int = 400) -> [Vertex] {
    var out: [Vertex] = []
    var start = CGPoint.zero
    func go(_ to: CGPoint, leaving: CGPoint, arriving: CGPoint) {
      guard var last = out.popLast() else { return }
      func direction(_ a: CGPoint, _ b: CGPoint) -> CGVector { CGVector(dx: b.x - a.x, dy: b.y - a.y) }
      var first = direction(last.point, leaving), end = direction(arriving, to)
      if first == .zero { first = direction(last.point, to) }
      if end == .zero { end = direction(last.point, to) }
      last.out = first
      out.append(last)
      out.append(Vertex(point: to, into: end))
    }
    path.applyWithBlock { e in
      guard out.count < max else { return }
      let p = e.pointee.points
      switch e.pointee.type {
      case .moveToPoint: start = p[0]; out.append(Vertex(point: p[0]))
      case .addLineToPoint: go(p[0], leaving: p[0], arriving: out.last?.point ?? p[0])
      case .addQuadCurveToPoint: go(p[1], leaving: p[0], arriving: p[0])
      case .addCurveToPoint: go(p[2], leaving: p[0], arriving: p[1])
      case .closeSubpath: if out.last?.point != start { go(start, leaving: start, arriving: out.last?.point ?? start) }
      @unknown default: break
      }
    }
    return out
  }
}
