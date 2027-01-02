import AppKit
import SuslikKit
import SuslikUI

// feature: chat.markdown
/// A drawing of an answer inside the chat's text: one character of the message's document, as high as the drawing is at
/// the line's width, painted from the same Drawing the iPhone shows. It is part of the text, so a selection runs across
/// it, Copy gives its title and nothing beside it moves. It keeps nothing: the document is shared by rows of any width.
final class DrawingAttachment: NSTextAttachment {
  let source: DrawingSource
  let scale: CGFloat

  init(_ source: DrawingSource, scale: CGFloat) {
    self.source = source
    self.scale = scale
    super.init(data: nil, ofType: nil)
    // Without a picture of its own the text system takes it for a file's icon and asks neither for its size nor for
    // what to draw (attachmentBounds, image(forBounds:)).
    image = Self.stand
  }

  nonisolated(unsafe) private static let stand = NSImage(size: NSSize(width: 1, height: 1))

  required init?(coder: NSCoder) { nil }

  func drawing(width: CGFloat) -> Drawing {
    DrawingCache.drawing(source, width: min(DrawingCache.maxWidth, width), fontScale: DrawingText.macScale * scale)
  }

  override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: NSRect, glyphPosition position: CGPoint,
                                 characterIndex charIndex: Int) -> NSRect {
    let d = drawing(width: max(40, lineFrag.width - 1))
    return NSRect(x: 0, y: 0, width: d.size.width, height: max(0.5, d.size.height))
  }

  override func image(forBounds imageBounds: NSRect, textContainer: NSTextContainer?, characterIndex charIndex: Int) -> NSImage? {
    let d = drawing(width: imageBounds.width)
    let image = NSImage(size: d.size, flipped: true) { _ in
      guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
      d.draw(in: ctx, palette: .app(NSAppearance.currentDrawing()))
      return true
    }
    // Painted where it stands, at the screen's own sharpness and in the look of the moment.
    image.cacheMode = .never
    image.accessibilityDescription = d.spoken
    return image
  }

  /// The document's piece for [source].
  static func text(_ source: DrawingSource, scale: CGFloat, paragraph: NSParagraphStyle) -> NSAttributedString {
    let s = NSMutableAttributedString(attachment: DrawingAttachment(source, scale: scale))
    // A hair of a font: the line is the drawing's height and no more.
    s.addAttributes([.paragraphStyle: paragraph, .font: NSFont.systemFont(ofSize: 1)], range: NSRange(location: 0, length: s.length))
    return s
  }
}

extension DrawingPalette {
  /// The app's colours in an AppKit look.
  static func app(_ look: NSAppearance) -> DrawingPalette {
    let dark = look.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    var page = RGBA(hex: dark ? 0x1e1e1e : 0xffffff), accent = RGBA(hex: dark ? 0x0a84ff : 0x007aff)
    look.performAsCurrentDrawingAppearance {
      func rgba(_ c: NSColor) -> RGBA? {
        c.usingColorSpace(.sRGB).map { RGBA(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent, alpha: $0.alphaComponent) }
      }
      page = rgba(.windowBackgroundColor) ?? page
      accent = rgba(.controlAccentColor) ?? accent
    }
    return app(dark: dark, page: page, accent: accent)
  }
}

// feature: chat.sources
/// A web source in the text of an answer: its words on a chip with the site's icon, drawn by MentionLayoutManager behind
/// them (SourceChipLook: the same chip the iPhone draws, and the app's own sources have under the reply).
enum SourceLook {
  /// On every character of a chip (a Box).
  static let key = NSAttributedString.Key("suslik.source")

  final class Box: NSObject {
    let pill: SourcePill
    init(_ p: SourcePill) { pill = p }
    override var hash: Int { pill.hashValue }
    override func isEqual(_ o: Any?) -> Bool { (o as? Box)?.pill == pill }
  }

  /// The chip's text at the text's [font].
  static func text(_ pill: SourcePill, font: NSFont, paragraph: NSParagraphStyle) -> NSAttributedString {
    let size = font.pointSize * SourceChipLook.inText
    let small = NSFont.systemFont(ofSize: size, weight: .medium)
    let base: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
                                               key: Box(pill), MentionLook.link: pill.url, .cursor: NSCursor.pointingHand, .toolTip: pill.url.absoluteString]
    func space(_ width: CGFloat) -> NSAttributedString {
      let s = SourceChipLook.space(width, size: size)
      return NSAttributedString(string: "\u{A0}", attributes: base.merging([.font: NSFont.systemFont(ofSize: s.font), .kern: s.kern]) { $1 })
    }
    let out = NSMutableAttributedString()
    out.append(space(size * (SourceChipLook.before + SourceChipLook.icon + SourceChipLook.after)))
    out.append(NSAttributedString(string: pill.shown, attributes: base))
    out.append(space(size * SourceChipLook.end))
    return out
  }

  /// The capsule and the icon behind the chip whose glyphs fill [rect] (view coordinates); [baseline] of its words.
  @MainActor static func draw(_ pill: SourcePill, in rect: NSRect, baseline: CGFloat, size: CGFloat) {
    let box = NSRect(x: rect.minX + 0.5, y: baseline - size * (0.95 + SourceChipLook.over), width: rect.width - 1, height: size * (1.2 + 2 * SourceChipLook.over))
    let shape = NSBezierPath(roundedRect: box, xRadius: box.height / 2, yRadius: box.height / 2)
    NSColor.labelColor.withAlphaComponent(SourceChipLook.fill).setFill()
    shape.fill()
    NSColor.labelColor.withAlphaComponent(SourceChipLook.edge).setStroke()
    shape.lineWidth = 1
    shape.stroke()
    let side = size * SourceChipLook.icon
    let icon = NSRect(x: box.minX + size * SourceChipLook.before, y: box.midY - side / 2, width: side, height: side)
    guard let ctx = NSGraphicsContext.current else { return }
    if let image = SiteIcons.shared.images[pill.host] {
      ctx.saveGraphicsState()
      NSBezierPath(roundedRect: icon, xRadius: side * 0.24, yRadius: side * 0.24).addClip()
      ctx.imageInterpolation = .high
      NSImage(cgImage: image, size: icon.size).draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
      ctx.restoreGraphicsState()
    } else {
      SiteIcons.shared.want(pill.host)
      globe?.draw(in: icon, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
  }

  @MainActor private static let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)?
    .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
}
