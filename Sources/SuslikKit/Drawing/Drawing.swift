import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// A drawing laid out at one width: what to paint, in order, in points from its top left corner. Made off the main thread,
/// kept (DrawingCache), painted by both apps with the colours of their look (`draw`).
public final class Drawing: @unchecked Sendable {
  /// One step of painting.
  enum Step {
    case save
    case restore
    case transform(CGAffineTransform)
    case clip(CGPath)
    /// Everything up to `endGroup` painted as one picture at this opacity.
    case beginGroup(CGFloat)
    case endGroup
    case fill(CGPath, Paint, evenOdd: Bool)
    case stroke(CGPath, Paint, Stroke)
    /// A line of text, its baseline's start here.
    case text(CTLine, CGPoint)
    /// One of the system's symbols in its box; where the system has none, [art] is drawn instead.
    case symbol(Symbol)
    /// What the next words and signs stand on, from the page up: their colours are made clear against it.
    case ground([DrawingColor])
  }

  struct Symbol {
    let name: String
    let rect: CGRect
    let weight: CGFloat
    let color: DrawingColor
    let ink: DrawingLook.Ink
    let art: [Step]
  }

  enum Paint {
    case color(DrawingColor)
    /// A colour that must be clear against its ground.
    case ink(DrawingColor, DrawingLook.Ink)
    case gradient(Gradient)
  }

  struct Stroke {
    var width: CGFloat = 1
    var cap: CGLineCap = .butt
    var join: CGLineJoin = .miter
    var miter: CGFloat = 4
    var dash: [CGFloat] = []
    var phase: CGFloat = 0
  }

  struct Gradient {
    var radial: Bool
    /// Line: from and to. Circle: its middle and where it starts from, in the gradient's own units.
    var from: CGPoint
    var to: CGPoint
    var radius: CGFloat
    /// 0...1 over the painted shape's box rather than the drawing's units.
    var inBox: Bool
    var transform: CGAffineTransform
    var stops: [(at: CGFloat, color: DrawingColor)]
  }

  public struct Link: Sendable {
    public let rect: CGRect
    public let url: URL
  }

  public let size: CGSize
  public let title: String
  /// Its texts in reading order (VoiceOver, after the title).
  public let texts: [String]
  public let links: [Link]
  let steps: [Step]
  /// Nothing could be drawn (only its title stands, or nothing at all).
  public let isEmpty: Bool

  init(size: CGSize, title: String, texts: [String], links: [Link], steps: [Step], isEmpty: Bool) {
    self.size = size; self.title = title; self.texts = texts; self.links = links; self.steps = steps; self.isEmpty = isEmpty
  }

  /// What VoiceOver reads: the title, then the texts.
  public var spoken: String {
    ([title] + texts).filter { !$0.isEmpty }.reduce("") { said, next in
      said.isEmpty ? next : said + (said.last.map { ".!?:;,…".contains($0) } == true ? " " : ". ") + next
    }
  }

  /// The link under a point, a finger's tolerance around it.
  public func link(at p: CGPoint, slack: CGFloat = 0) -> URL? {
    links.first { $0.rect.contains(p) }?.url ?? links.first { $0.rect.insetBy(dx: -slack, dy: -slack).contains(p) }?.url
  }

  /// Paints it in a context whose y grows downwards (a flipped view's, UIKit's, SwiftUI's Canvas).
  public func draw(in ctx: CGContext, palette: DrawingPalette) {
    ctx.saveGState()
    defer { ctx.restoreGState() }
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.clip(to: CGRect(origin: .zero, size: size).insetBy(dx: -2, dy: -2))
    var ground = palette.page
    paint(steps, in: ctx, palette, &ground)
  }

  private func paint(_ steps: [Step], in ctx: CGContext, _ palette: DrawingPalette, _ ground: inout DrawingPalette.RGBA) {
    for step in steps {
      switch step {
      case .save: ctx.saveGState()
      case .restore: ctx.restoreGState()
      case .transform(let t): ctx.concatenate(t)
      case .clip(let p):
        // An empty path clips nothing in Core Graphics: here it hides everything.
        if p.isEmpty { ctx.clip(to: CGRect.zero) } else { ctx.addPath(p); ctx.clip() }
      case .beginGroup(let a):
        ctx.saveGState()
        ctx.setAlpha(a)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
      case .endGroup:
        ctx.endTransparencyLayer()
        ctx.restoreGState()
      case .fill(let p, let paint, let evenOdd):
        switch paint {
        case .color, .ink:
          ctx.setFillColor(Drawing.color(paint, palette, ground))
          ctx.addPath(p)
          ctx.fillPath(using: evenOdd ? .evenOdd : .winding)
        case .gradient(let g):
          ctx.saveGState()
          ctx.addPath(p)
          ctx.clip(using: evenOdd ? .evenOdd : .winding)
          Drawing.paint(g, over: p.boundingBoxOfPath, in: ctx, palette)
          ctx.restoreGState()
        }
      case .stroke(let p, let paint, let s):
        switch paint {
        case .color, .ink:
          ctx.setStrokeColor(Drawing.color(paint, palette, ground))
          ctx.setLineWidth(s.width)
          ctx.setLineCap(s.cap)
          ctx.setLineJoin(s.join)
          ctx.setMiterLimit(s.miter)
          ctx.setLineDash(phase: s.phase, lengths: s.dash)
          ctx.addPath(p)
          ctx.strokePath()
        case .gradient(let g):
          let dashed = s.dash.isEmpty ? p : p.copy(dashingWithPhase: s.phase, lengths: s.dash)
          let outline = dashed.copy(strokingWithWidth: s.width, lineCap: s.cap, lineJoin: s.join, miterLimit: s.miter)
          ctx.saveGState()
          ctx.addPath(outline)
          ctx.clip()
          Drawing.paint(g, over: p.boundingBoxOfPath, in: ctx, palette)
          ctx.restoreGState()
        }
      case .text(let line, let at):
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
          let a = CTRunGetAttributes(run) as NSDictionary
          let color = (a[DrawingText.colorKey] as? DrawingText.ColorBox)?.color ?? .text
          ctx.setFillColor(palette.ink(color, on: ground, .words).cgColor)
          ctx.textPosition = at
          CTRunDraw(run, ctx, CFRange(location: 0, length: 0))
        }
      case .symbol(let s):
        if !Drawing.paint(s, in: ctx, palette, ground) { paint(s.art, in: ctx, palette, &ground) }
      case .ground(let list):
        ground = list.reduce(palette.page) { palette.rgba($1).over($0) }
      }
    }
  }

  private static func color(_ p: Paint, _ palette: DrawingPalette, _ ground: DrawingPalette.RGBA) -> CGColor {
    switch p {
    // Settled on what is under it, as a card is: a row marked in a colour does not muddy it.
    case .color(let c): if case .soft = c { palette.rgba(c).over(ground).cgColor } else { palette.cgColor(c) }
    case .ink(let c, let ink): palette.ink(c, on: ground, ink).cgColor
    case .gradient(let g): palette.cgColor(g.stops.first?.color ?? .text)
    }
  }

  private struct SymbolKey: Hashable { let name: String, side: Int, weight: CGFloat }
  private struct SymbolPictures: @unchecked Sendable { var made: [SymbolKey: CGImage?] = [:] }
  private static let symbolPictures = Mutex(SymbolPictures())

  /// A symbol as sharp as the pixels it lands on. False when the system has none of its name.
  private static func paint(_ s: Symbol, in ctx: CGContext, _ palette: DrawingPalette, _ ground: DrawingPalette.RGBA) -> Bool {
    guard let make = palette.symbols?.make else { return false }
    // Room around it: some symbols are a little wider than their box.
    let box = s.rect.insetBy(dx: -s.rect.width * 0.1, dy: -s.rect.height * 0.1)
    let t = ctx.userSpaceToDeviceSpaceTransform
    let scale = sqrt(abs(t.a * t.d - t.b * t.c))
    guard scale > 0, scale.isFinite, box.width > 0 else { return true }
    let side = min(2048, max(4, Int((box.width * scale).rounded())))
    let key = SymbolKey(name: s.name, side: side, weight: s.weight)
    let picture = symbolPictures.withLock { p in
      if let hit = p.made[key] { return Unchecked(hit) }
      let made = make(s.name, side, s.rect.width * CGFloat(side) / box.width * DrawingLook.symbolSize, s.weight)
      if p.made.count > 400 { p.made.removeAll() }
      p.made[key] = .some(made)
      return Unchecked(made)
    }.value
    guard let picture else { return false }
    // On whole pixels, so that its lines are not smeared over two.
    var at = box
    if t.b == 0, t.c == 0 {
      let d = box.applying(t)
      at = CGRect(x: d.minX.rounded(), y: d.minY.rounded(), width: CGFloat(side), height: CGFloat(side)).applying(t.inverted())
    }
    ctx.saveGState()
    ctx.translateBy(x: at.minX, y: at.maxY)
    ctx.scaleBy(x: 1, y: -1)
    let here = CGRect(origin: .zero, size: at.size)
    ctx.clip(to: here, mask: picture)
    ctx.setFillColor(palette.ink(s.color, on: ground, s.ink).cgColor)
    ctx.fill(here)
    ctx.restoreGState()
    return true
  }

  private static func paint(_ g: Gradient, over box: CGRect, in ctx: CGContext, _ palette: DrawingPalette) {
    guard let first = g.stops.first, let last = g.stops.last, !box.isNull, box.width.isFinite, box.height.isFinite else { return }
    guard g.stops.count > 1,
          let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: g.stops.map { palette.cgColor($0.color) } as CFArray,
                                    locations: g.stops.map(\.at)) else {
      ctx.setFillColor(palette.cgColor(first.color))
      ctx.fill(box.insetBy(dx: -abs(box.width) - 50, dy: -abs(box.height) - 50))
      return
    }
    ctx.saveGState()
    defer {
      ctx.restoreGState()
      if let grain { ctx.draw(grain, in: CGRect(x: box.minX, y: box.minY, width: 64, height: 64), byTiling: true) }
    }
    if g.inBox {
      guard box.width > 0, box.height > 0 else {
        // A flat line has no box to spread the colours over (SVG paints nothing): its last colour shows.
        ctx.setFillColor(palette.cgColor(last.color))
        ctx.fill(box.insetBy(dx: -50, dy: -50))
        return
      }
      ctx.concatenate(CGAffineTransform(a: box.width, b: 0, c: 0, d: box.height, tx: box.minX, ty: box.minY))
    }
    ctx.concatenate(g.transform)
    let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    if g.radial {
      ctx.drawRadialGradient(gradient, startCenter: g.to, startRadius: 0, endCenter: g.from, endRadius: max(0.0001, g.radius), options: options)
    } else {
      ctx.drawLinearGradient(gradient, start: g.from, end: g.to, options: options)
    }
  }

  /// A grain of one level of brightness, two pixels a point: a soft gradient has only a few levels to fall through, and
  /// without it they show as stripes and rings.
  private static let grain: CGImage? = {
    let side = 128
    var px = [UInt8](repeating: 0, count: side * side * 4)
    var seed: UInt32 = 2_463_534_242
    for i in 0..<side * side {
      seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
      // White, black or nothing, at the least opacity there is.
      let n = seed % 3
      if n < 2 { px[i * 4 + 3] = 1 }
      if n == 0 { px[i * 4] = 1; px[i * 4 + 1] = 1; px[i * 4 + 2] = 1 }
    }
    guard let data = CGDataProvider(data: Data(px) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue), provider: data, decode: nil,
                   shouldInterpolate: false, intent: .defaultIntent)
  }()

  /// The drawing as a picture of its own on the page's colour, [scale] pixels a point (Copy, Save and Share as PNG).
  public func png(palette: DrawingPalette, scale: CGFloat = 3, margin: CGFloat = 16) -> Data? {
    guard let image = image(palette: palette, scale: scale, margin: margin) else { return nil }
    let data = NSMutableData()
    guard let to = CGImageDestinationCreateWithData(data as CFMutableData, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(to, image, [kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale] as CFDictionary)
    return CGImageDestinationFinalize(to) ? data as Data : nil
  }

  /// As pixels; on nothing ([onPage] false) where what is under it shows.
  public func image(palette: DrawingPalette, scale: CGFloat, margin: CGFloat = 0, onPage: Bool = true) -> CGImage? {
    let w = Int(ceil((size.width + 2 * margin) * scale)), h = Int(ceil((size.height + 2 * margin) * scale))
    guard w > 0, h > 0, w <= 16_384, h <= 16_384, let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    if onPage {
      ctx.setFillColor(palette.page.cgColor)
      ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    }
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: margin, y: margin)
    draw(in: ctx, palette: palette)
    return ctx.makeImage()
  }

  /// A file name for it: its title, or "Drawing".
  public var fileName: String {
    let clean = title.replacingOccurrences(of: "[/:\\\\\\p{Cc}]", with: "-", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    return (clean.isEmpty ? String(localized: "Drawing") : String(clean.prefix(80))) + ".png"
  }
}
