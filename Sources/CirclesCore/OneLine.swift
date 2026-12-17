import Foundation

/// A name or a title from outside as a screen draws it (spec §8.2 "The app signs only what it shows"): one line, with
/// line breaks made spaces and hidden characters (controls, bidi, format, tags, fillers) taken out, so it can neither
/// pass as another line nor hide one. nil when nothing readable is left: a blank name is no name.
public enum OneLine {
  /// A piece the signer already made one clean line, as it is; nil when it is blank, or holds a line break, a control, or a
  /// hidden or direction-changing character: what is drawn would not be what was sealed.
  public static func exact(_ s: String?) -> String? {
    guard let s, !s.isEmpty, s.unicodeScalars.allSatisfy({ $0.value == 0x20 || !(hidden($0) || $0.properties.isWhitespace) }),
      s.contains(where: { $0 != " " }) else { return nil }
    return s
  }

  /// Controls, formats, private use, default-ignorables and the blank braille: what a screen does not show. A letter this
  /// device's Unicode is too old to name is not one of them.
  static func hidden(_ u: Unicode.Scalar) -> Bool {
    switch u.properties.generalCategory {
    case .control, .format, .privateUse, .surrogate, .lineSeparator, .paragraphSeparator: true
    default: u.properties.isDefaultIgnorableCodePoint || u.value == 0x2800
    }
  }

  public static func clean(_ s: String?) -> String? {
    guard let s else { return nil }
    var out = String.UnicodeScalarView()
    for u in s.precomposedStringWithCanonicalMapping.unicodeScalars {
      if u.properties.isWhitespace {
        if let last = out.last, last != " " { out.append(" ") }
      } else if !hidden(u) {
        out.append(u)
      }
    }
    if out.last == " " { out.removeLast() }
    return out.isEmpty ? nil : String(out)
  }
}
