import Foundation

/// The owner's name an invite link carries (PROTOCOL.md, "The invite link", field `n`), for the invite page to greet
/// with before sign-in. Unsigned: it sits beside the signed invite's fields in the fragment, and the page cleans it
/// again on read. Shared vectors: frontdesk/vectors/invite_name.json.
public enum InviteName {
  public static let maxClusters = 64
  public static let maxBytes = 512

  /// Bidi_Control: the marks (U+061C, U+200E, U+200F), the embeddings and overrides (U+202A–E), the isolates (U+2066–9).
  static let bidi: Set<UInt32> = Set(0x202A...0x202E).union(0x2066...0x2069).union([0x200E, 0x200F, 0x061C])
  /// The general categories dropped whole: Cc, Zl, Zp.
  static let dropped: Set<Unicode.GeneralCategory> = [.control, .lineSeparator, .paragraphSeparator]

  /// [s] as the link carries it, nil when nothing is left (the field is then left out), in PROTOCOL's order:
  /// 1. drop Cc, Zl, Zp and Bidi_Control (a joiner and other format characters stay);
  /// 2. trim Unicode White_Space at both ends (no-break and ideographic spaces go, U+FEFF stays);
  /// 3. keep the first 64 extended grapheme clusters;
  /// 4. while its UTF-8 is over 512 bytes, drop the last cluster.
  public static func clean(_ s: String) -> String? {
    var kept = s.unicodeScalars.filter { !dropped.contains($0.properties.generalCategory) && !bidi.contains($0.value) }[...]
    while let f = kept.first, f.properties.isWhitespace { kept.removeFirst() }
    while let l = kept.last, l.properties.isWhitespace { kept.removeLast() }
    var t = String(String(String.UnicodeScalarView(kept)).prefix(maxClusters))
    while t.utf8.count > maxBytes { t.removeLast() }
    return t.isEmpty ? nil : t
  }

  /// The fragment's `n` value: base64url, no padding, of the cleaned name's UTF-8; nil to leave the field out.
  public static func field(_ s: String) -> String? { clean(s).map { Bytes.b64u(Data($0.utf8)) } }
}
