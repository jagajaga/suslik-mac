import CoreGraphics
import Foundation

/// A colour of a drawing: a name the app fills from its own look when it paints, so the same drawing fits light and dark,
/// or a fixed one.
enum DrawingColor: Hashable, Sendable {
  typealias Name = DrawingPalette.Role

  case named(Name, opacity: CGFloat)
  /// The soft container of a hue: what a box filled with a thin tint of it is (DrawingLook).
  case soft(Name)
  /// A whole hue with words on it.
  case solid(Name)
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
    case .soft, .solid: self
    case .fixed(let r, let g, let b, let o): .fixed(red: r, green: g, blue: b, opacity: o * by)
    }
  }
}
