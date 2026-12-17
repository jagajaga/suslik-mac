import Foundation

/// The canonical form of a body he writes, as far as it changes a text that passes (PROTOCOL.md §11, steps 2 and 3;
/// frontdesk/canonical.py is the reference): NFC, then each run of white space made one space, one line break if it holds
/// one, or a blank line if it holds more, with the lines and the whole trimmed. He is shown exactly this text and signs it.
/// What a body may not hold (BodyCheck's characters, links, scripts) is refused, never taken out.
public enum BodyForm {
  public static func of(_ text: String) -> String {
    var out = String.UnicodeScalarView()
    var breaks = 0, run = false, last: Unicode.Scalar = " "
    for u in text.precomposedStringWithCanonicalMapping.unicodeScalars {
      if u.properties.isWhitespace {
        // CR LF is one break
        if isBreak(u), !(run && u == "\n" && last == "\r") { breaks += 1 }
        run = true
        last = u
        continue
      }
      if run { out.append(contentsOf: (breaks > 1 ? "\n\n" : breaks == 1 ? "\n" : " ").unicodeScalars) }
      (run, breaks) = (false, 0)
      out.append(u)
    }
    // a run at either end is nothing, and one between words is a whole run, so no line keeps a space at its edge
    while let f = out.first, f == " " || f == "\n" { out.removeFirst() }
    return String(out)
  }

  private static func isBreak(_ u: Unicode.Scalar) -> Bool { [0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029].contains(u.value) }
}
