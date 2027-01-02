import CoreGraphics
import SwiftUI
import Synchronization
import SuslikKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// The system's part of a drawing's look (DrawingLook has the rest): its colours, the app's own where it has them, and
// its symbols, as the device has them in the look and the contrast of the moment.

extension DrawingPalette {
  private static let roles: [Role: Color] = [
    .text: .primary, .muted: .secondaryText, .border: .separatorLine, .surface: .surfaceFill, .card: .quietFill,
    .red: .red, .orange: .systemOrange, .yellow: .yellow, .green: .green, .teal: .systemTeal, .blue: .blue, .violet: .purple,
    .pink: .systemPink, .brown: .brown, .grey: .gray,
  ]

  private struct Look: Hashable { let dark: Bool, increased: Bool, page: RGBA, accent: RGBA }
  private static let made = Mutex<[Look: DrawingPalette]>([:])

  /// The app's colours in a look, on [page].
  static func app(dark: Bool, increased: Bool, page: Color = .chatPage) -> DrawingPalette {
    let read = { (c: Color) in rgba(c, dark: dark, increased: increased) }
    let look = Look(dark: dark, increased: increased, page: read(page), accent: read(.accentColor))
    return made.withLock { m in
      if let hit = m[look] { return hit }
      var colors = roles.mapValues(read)
      colors[.bg] = look.page
      colors[.accent] = look.accent
      let p = DrawingPalette(dark: dark, increased: increased, colors: colors, symbols: system)
      if m.count > 20 { m.removeAll() }
      m[look] = p
      return p
    }
  }

  /// In the look a view has.
  static func app(_ e: EnvironmentValues) -> DrawingPalette {
    app(dark: e.colorScheme == .dark, increased: e.colorSchemeContrast == .increased, page: e.drawingPage ?? .chatPage)
  }

  #if os(macOS)
  /// In an AppKit look.
  public static func app(_ look: NSAppearance) -> DrawingPalette {
    app(dark: look.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, increased: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
  }

  private static func rgba(_ c: Color, dark: Bool, increased: Bool) -> RGBA {
    var out = RGBA(hex: 0x808080)
    // With more contrast set, these are the clearer ones by themselves.
    NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      guard let s = NSColor(c).usingColorSpace(.sRGB) else { return }
      out = RGBA(red: s.redComponent, green: s.greenComponent, blue: s.blueComponent, alpha: s.alphaComponent)
    }
    return out
  }
  #else
  /// In a UIKit look.
  public static func app(_ look: UITraitCollection) -> DrawingPalette {
    app(dark: look.userInterfaceStyle == .dark, increased: look.accessibilityContrast == .high)
  }

  private static func rgba(_ c: Color, dark: Bool, increased: Bool) -> RGBA {
    let traits = UITraitCollection { $0.userInterfaceStyle = dark ? .dark : .light; $0.accessibilityContrast = increased ? .high : .normal }
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard UIColor(c).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a) else { return RGBA(hex: 0x808080) }
    return RGBA(red: min(1, max(0, r)), green: min(1, max(0, g)), blue: min(1, max(0, b)), alpha: a)
  }
  #endif

  /// SF Symbols.
  private static let system = Symbols { name, side, size, weight in
    // Symbols are drawn in colour only: their cover is taken from it.
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    let whole = CGFloat(side)
    /// In the middle, smaller when it is wider than its picture.
    func place(_ s: CGSize) -> CGRect {
      let k = min(1, whole * 0.94 / max(s.width, s.height, 1))
      return CGRect(x: (whole - s.width * k) / 2, y: (whole - s.height * k) / 2, width: s.width * k, height: s.height * k)
    }
    #if os(macOS)
    let steps: [NSFont.Weight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
    let look = NSImage.SymbolConfiguration(pointSize: size, weight: steps[min(8, max(0, Int(weight / 100) - 1))]).applying(.init(paletteColors: [.white]))
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look) else { return nil }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    image.draw(in: place(image.size))
    NSGraphicsContext.restoreGraphicsState()
    #else
    let steps: [UIImage.SymbolWeight] = [.ultraLight, .thin, .light, .regular, .medium, .semibold, .bold, .heavy, .black]
    let look = UIImage.SymbolConfiguration(pointSize: size, weight: steps[min(8, max(0, Int(weight / 100) - 1))])
    guard let image = UIImage(systemName: name, withConfiguration: look)?.withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
    ctx.translateBy(x: 0, y: whole)
    ctx.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(ctx)
    image.draw(in: place(image.size))
    UIGraphicsPopContext()
    #endif
    guard let px = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    let cover = Data((0..<side * side).map { px[$0 * 4 + 3] })
    return CGDataProvider(data: cover as CFData).flatMap {
      CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
  }
}

private extension Color {
  /// A step further from the page than a card: UIKit's fill for large shapes.
  static var surfaceFill: Color {
    #if os(macOS)
    Color.primary.opacity(0.08)
    #else
    Color(uiColor: .tertiarySystemFill)
    #endif
  }
}
