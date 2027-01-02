import CoreText
import SwiftUI
import ImageIO
import SuslikKit

// feature: chat.sources
/// The icons of the sites answers name as their sources, from the gateway only (GET /api/v1/site-icon), each asked for
/// once. Until one is there, and where there is none, the chip shows the app's own globe.
@MainActor @Observable public final class SiteIcons {
  public static let shared = SiteIcons()
  /// An icon arrived: chips drawn by AppKit are drawn again.
  public static let arrived = Notification.Name("suslik.siteIcon")

  public private(set) var images: [String: CGImage] = [:]
  @ObservationIgnored private var asked: [String: Date] = [:]
  /// Where the Mac's chat asks (the iPhone's views have it in their environment).
  @ObservationIgnored public var backend: Backend?

  /// Asks for [host]'s icon when it is not known. A site without one is not asked again; a failed try (no connection)
  /// is made again after a minute.
  public func want(_ host: String, from given: Backend? = nil) {
    guard let backend = given ?? backend, images[host] == nil else { return }
    if let last = asked[host], Date.now.timeIntervalSince(last) < 60 { return }
    asked[host] = .now
    Task {
      do {
        let data = try await backend.siteIcon(host: host)
        guard let image = await Task.detached(operation: { Self.decode(data) }).value else { asked[host] = .distantFuture; return }
        images[host] = image
        NotificationCenter.default.post(name: Self.arrived, object: host)
      } catch let e as GatewayError where (400..<500).contains(e.status) && e.status != 401 {
        asked[host] = .distantFuture
      } catch {}
    }
  }

  /// A small picture of it, whatever size the site had.
  nonisolated static func decode(_ data: Data) -> CGImage? {
    guard data.count <= 1 << 20, let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceShouldCacheImmediately: true,
                                                        kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary)
  }
}

/// How a source's chip looks, wherever it is drawn (the row of the app's own sources, a web source in the text of an
/// answer, here and in the Mac's AppKit text): one look, so they cannot drift apart.
public enum SourceChipLook {
  public static let fill: CGFloat = 0.07
  public static let edge: CGFloat = 0.09
  /// Of the text around it, a chip in the text is this large.
  public static let inText: CGFloat = 0.84
  /// The icon's side, and the spaces before it, after it and at the chip's end, each of the chip's own text size.
  public static let icon: CGFloat = 1.12
  public static let before: CGFloat = 0.45
  public static let after: CGFloat = 0.32
  public static let end: CGFloat = 0.6
  /// How far the chip reaches above and below its text, of its size.
  public static let over: CGFloat = 0.18

  /// A chip's space [width] wide beside words of [size]: a space that does not break, in a font large enough that the
  /// line has room for the whole chip and two lines of chips do not touch, and the kerning that makes it that wide.
  public static func space(_ width: CGFloat, size: CGFloat) -> (font: CGFloat, kern: CGFloat) {
    let font = size * 1.35
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{A0}", attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateUIFontForLanguage(.system, font, nil) as Any]))
    return (font, width - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)))
  }
}

/// Text of an answer with its sources as chips where they stand. Everything else is the Text it always was: selected,
/// copied and read aloud as text.
struct SourceText: View {
  let text: AttributedString
  @Environment(\.backend) private var backend
  @Environment(\.font) private var font
  @Environment(\.fontResolutionContext) private var fonts
  @ScaledMetric(relativeTo: .body) private var body17: CGFloat = 17
  @Environment(\.openURL) private var openURL

  init(_ text: AttributedString) { self.text = text }

  var body: some View {
    let pills = Markdown.pills(text)
    if pills.isEmpty { Text(text) } else { chips(pills) }
  }

  /// The chip's text size.
  private var size: CGFloat {
    #if os(macOS)
    13 * SourceChipLook.inText
    #else
    body17 * SourceChipLook.inText
    #endif
  }

  private func chips(_ pills: [(range: Range<AttributedString.Index>, pill: SourcePill)]) -> some View {
    var out = Text(verbatim: "")
    var at = text.startIndex
    for (i, p) in pills.enumerated() {
      out = out + Text(AttributedString(text[at..<p.range.lowerBound]))
      // Room for the icon and the chip's ends is kerning on spaces that do not break.
      func space(_ width: CGFloat) -> AttributedString {
        let s = SourceChipLook.space(width, size: size)
        var a = AttributedString("\u{A0}")
        a.font = .system(size: s.font)
        a.kern = s.kern
        return a
      }
      var words = AttributedString(p.pill.shown)
      words.font = .system(size: size, weight: .medium)
      words.foregroundColor = .secondary
      var chip = space(size * (SourceChipLook.before + SourceChipLook.icon + SourceChipLook.after)) + words + space(size * SourceChipLook.end)
      chip.link = p.pill.url
      out = out + Text(chip).customAttribute(SourceMark(index: i, host: p.pill.host))
      at = p.range.upperBound
    }
    out = out + Text(AttributedString(text[at...]))
    return out.textRenderer(SourceRenderer(icons: SiteIcons.shared.images, size: size))
      .tint(Color.accentColor)
      .onAppear { for p in pills { SiteIcons.shared.want(p.pill.host, from: backend) } }
  }
}

struct SourceMark: TextAttribute { let index: Int; let host: String }

/// Draws the capsule and the icon behind a chip's words, and every other word as it is.
struct SourceRenderer: TextRenderer {
  let icons: [String: CGImage]
  let size: CGFloat

  var displayPadding: EdgeInsets { EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 2) }

  func draw(layout: Text.Layout, in ctx: inout GraphicsContext) {
    for line in layout {
      var boxes: [(mark: SourceMark, rect: CGRect)] = []
      for run in line {
        guard let mark = run[SourceMark.self] else { continue }
        let b = run.typographicBounds
        // The words' own height, whatever run it is.
        let r = CGRect(x: b.rect.minX, y: b.origin.y - size * 0.95, width: b.rect.width, height: size * 1.2)
        if let last = boxes.last, last.mark.index == mark.index { boxes[boxes.count - 1].rect = last.rect.union(r) } else { boxes.append((mark, r)) }
      }
      for (mark, r) in boxes {
        let box = r.insetBy(dx: 0.5, dy: -size * SourceChipLook.over)
        let shape = Path(roundedRect: box, cornerRadius: box.height / 2)
        ctx.fill(shape, with: .color(.primary.opacity(SourceChipLook.fill)))
        ctx.stroke(shape, with: .color(.primary.opacity(SourceChipLook.edge)), lineWidth: 1)
        let side = size * SourceChipLook.icon
        let icon = CGRect(x: box.minX + size * SourceChipLook.before, y: box.midY - side / 2, width: side, height: side)
        if let image = icons[mark.host] {
          var c = ctx
          c.clip(to: Path(roundedRect: icon, cornerRadius: side * 0.24))
          c.draw(Image(decorative: image, scale: 1), in: icon)
        } else {
          var globe = ctx.resolve(Image(systemName: "globe"))
          globe.shading = .color(.secondary)
          ctx.draw(globe, in: icon)
        }
      }
      ctx.draw(line)
    }
  }
}
