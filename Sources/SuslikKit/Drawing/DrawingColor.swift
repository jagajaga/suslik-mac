import CoreGraphics
import Foundation

/// A colour of a drawing: a name the app fills from its own look when it paints, so the same drawing fits light and dark,
/// or a fixed one.
enum DrawingColor: Hashable, Sendable {
  enum Name: String, CaseIterable, Sendable {
    case text, muted, border, surface, card, bg, accent
    case red, orange, yellow, green, teal, blue, violet, pink, brown, grey
  }

  case named(Name, opacity: CGFloat)
  case fixed(red: CGFloat, green: CGFloat, blue: CGFloat, opacity: CGFloat)

  static let text = DrawingColor.named(.text, opacity: 1)
  static let muted = DrawingColor.named(.muted, opacity: 1)
  static let accent = DrawingColor.named(.accent, opacity: 1)

  /// What an attribute names: nil for `none`, [current] for `currentColor`, the text's colour for anything unknown.
  static func parse(_ value: String, current: DrawingColor = .text) -> DrawingColor? {
    var s = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if s == "none" || s == "transparent" { return nil }
    if s.hasPrefix("var("), s.hasSuffix(")") {
      s = s.dropFirst(4).dropLast().split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
      if s.hasPrefix("--") { s = String(s.dropFirst(2)) }
    }
    var opacity: CGFloat = 1
    if let slash = s.firstIndex(of: "/") {
      if let p = DrawingNumber.value(String(s[s.index(after: slash)...])) { opacity = min(1, max(0, p / 100)) }
      s = String(s[..<slash]).trimmingCharacters(in: .whitespaces)
    }
    if s == "currentcolor" { return current.faded(opacity) }
    if s == "gray" { s = "grey" }
    if let name = Name(rawValue: s) { return .named(name, opacity: opacity) }
    if s.hasPrefix("#"), let hex = Int(s.dropFirst(), radix: 16), !s.contains("-"), !s.contains("+") {
      if s.utf8.count == 7 {
        return .fixed(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, opacity: opacity)
      }
      if s.utf8.count == 4 {
        return .fixed(red: CGFloat(hex >> 8 & 15) / 15, green: CGFloat(hex >> 4 & 15) / 15, blue: CGFloat(hex & 15) / 15, opacity: opacity)
      }
    }
    return .named(.text, opacity: opacity)
  }

  func faded(_ by: CGFloat) -> DrawingColor {
    switch self {
    case .named(let n, let o): .named(n, opacity: o * by)
    case .fixed(let r, let g, let b, let o): .fixed(red: r, green: g, blue: b, opacity: o * by)
    }
  }
}

/// The colours a drawing's names stand for in one look of an app. The hues have a light and a dark value each; the page,
/// its text and the accent are the app's own (SuslikUI's Platform).
public struct DrawingPalette: Hashable, Sendable {
  public struct RGBA: Hashable, Sendable {
    public var red, green, blue, alpha: CGFloat
    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 1) {
      self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }
    public init(hex: Int, alpha: CGFloat = 1) {
      self.init(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }
  }

  public let dark: Bool
  private var colors: [DrawingColor.Name: RGBA]

  private init(dark: Bool, _ hex: [DrawingColor.Name: Int]) {
    self.dark = dark
    colors = hex.mapValues { RGBA(hex: $0) }
  }

  public static let light = DrawingPalette(dark: false, [
    .text: 0x1a1a1c, .muted: 0x66666c, .border: 0xd2d2d7, .surface: 0xececef, .card: 0xf5f5f7, .bg: 0xffffff, .accent: 0x007aff,
    .red: 0xcf3a3a, .orange: 0xc2570c, .yellow: 0xa87400, .green: 0x16884f, .teal: 0x0c8585, .blue: 0x1f74d8, .violet: 0x6552d9,
    .pink: 0xc0398b, .brown: 0x8a5a2b, .grey: 0x66707d,
  ])
  public static let darkLook = DrawingPalette(dark: true, [
    .text: 0xf2f2f5, .muted: 0xa0a0a7, .border: 0x454549, .surface: 0x2c2c2f, .card: 0x1c1c1f, .bg: 0x000000, .accent: 0x0a84ff,
    .red: 0xff7070, .orange: 0xff9142, .yellow: 0xf2c037, .green: 0x3ecb83, .teal: 0x35c9c3, .blue: 0x57adff, .violet: 0xa093ff,
    .pink: 0xf586c4, .brown: 0xcf9d6c, .grey: 0x9aa4b2,
  ])

  /// The app's own page and accent in place of the plain ones.
  public func with(page: RGBA? = nil, card: RGBA? = nil, surface: RGBA? = nil, border: RGBA? = nil, accent: RGBA? = nil) -> DrawingPalette {
    var p = self
    if let page { p.colors[.bg] = page }
    if let card { p.colors[.card] = card }
    if let surface { p.colors[.surface] = surface }
    if let border { p.colors[.border] = border }
    if let accent { p.colors[.accent] = accent }
    return p
  }

  public var page: RGBA { colors[.bg] ?? RGBA(hex: dark ? 0 : 0xffffff) }

  func rgba(_ c: DrawingColor) -> RGBA {
    switch c {
    case .named(let n, let o):
      var v = colors[n] ?? RGBA(hex: 0x808080)
      // A thin tint ("blue/10") is nearly lost on a black page: a little more of it there reads as it does on a grey one.
      v.alpha *= o < 0.35 && onBlack && !DrawingPalette.plain.contains(n) ? o * 1.4 : o
      return v
    case .fixed(let r, let g, let b, let o): return RGBA(red: r, green: g, blue: b, alpha: o)
    }
  }

  private static let plain: Set<DrawingColor.Name> = [.text, .muted, .border, .surface, .card, .bg]
  private var onBlack: Bool { dark && page.red + page.green + page.blue < 0.15 }

  func cgColor(_ c: DrawingColor) -> CGColor { rgba(c).cgColor }
}
