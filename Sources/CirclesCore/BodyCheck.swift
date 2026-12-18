import Foundation

/// The app's own check of a body the server put in canonical form (spec §8.2 "The canonical form of a body";
/// frontdesk/canonical.py is the reference). The server canonicalises; the app re-hashes exactly the text it shows and
/// refuses one that still carries what the form never lets through: format, bidi, tag and private-use characters,
/// variation selectors and default-ignorables outside emoji sequences, controls other than a line break, text not in
/// NFC, untrimmed or repeated spaces. Script rules (UTS #39), URLs and the Unicode-14 "unassigned" table stay the
/// server's and the sender's: this is a second look at what the owner is about to sign, not a second canonicaliser.
public enum BodyCheck {
  /// The longest body the server takes, in code points (canonical.MAX_CHARS).
  public static let longest = 2000

  /// nil when the text may be shown and signed as it is; else the code and the first offending character.
  public static func refusal(_ text: String) -> (code: String, char: String)? {
    if text.isEmpty { return ("empty", "") }
    if Array(text.precomposedStringWithCanonicalMapping.unicodeScalars) != Array(text.unicodeScalars) { return ("nfc", "") }
    if text.hasPrefix(" ") || text.hasSuffix(" ") || text.contains("  ") { return ("space", "U+0020") }
    for ch in text {
      let scalars = Array(ch.unicodeScalars)
      // an emoji sequence: a grapheme of several scalars starting with an emoji (a keycap's digit is one too)
      let emoji = scalars.count > 1 && scalars[0].properties.isEmoji || scalars.contains { $0.properties.isEmojiPresentation }
      for u in scalars {
        let p = u.properties
        let code: String?
        switch u.value {
        case 0x0A: code = nil
        case 0x00...0x1F, 0x7F...0x9F: code = "control"
        case 0x202A...0x202E, 0x2066...0x2069, 0x200E, 0x200F, 0x061C: code = "bidi"
        case 0xE0000...0xE007F: code = emoji ? nil : "tag"
        case 0xFE00...0xFE0F, 0xE0100...0xE01EF: code = emoji ? nil : "variation_selector"
        case 0x200D: code = emoji ? nil : "format"
        case 0x20E3: code = emoji ? nil : "marks"
        case 0xE000...0xF8FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD: code = "private_use"
        default:
          if p.generalCategory == .format { code = "format" }
          else if p.isDefaultIgnorableCodePoint { code = "default_ignorable" }
          else if p.generalCategory == .unassigned { code = "unassigned" }
          else if p.isWhitespace && u.value != 0x20 { code = "space" }
          else { code = nil }
        }
        if let code { return (code, String(format: "U+%04X", u.value)) }
      }
    }
    return nil
  }
}
