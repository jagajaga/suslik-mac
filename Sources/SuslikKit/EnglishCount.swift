import Foundation

/// "1 meeting", "3 meetings": a count in English text that is not the app's own wording: what the demo stands in for
/// the server (titles, details), log lines, file names the Android app shares. The app's own words go through the
/// string catalog instead (`String(localized: "\(n) meetings")`, `Text("\(n) meetings")`), which has the plural forms
/// of each language; PluralGuardTests fails on a count written straight into a string.
public enum EnglishCount {
  /// [n] and the noun, singular for 1 only; [other] when the plural is not [one] + "s" ("person", "people").
  public static func of(_ n: Int, _ one: String, _ other: String? = nil) -> String {
    "\(n) " + (n == 1 ? one : other ?? one + "s")
  }
}
