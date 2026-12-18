import Foundation

/// A served word with a count ({n}) comes in one form per CLDR plural category, "<key>#<form>", and never bare; the
/// words name their own language ("lang", the one actually served). This is the one reader that picks the form:
/// every screen that fills {n} goes through `word(_:_:n:)`.
public enum Plural {
  /// The languages whose rules this knows; a word map in any other (or naming none) reads its #other form.
  public static func knows(_ lang: String?) -> Bool { lang == "en" || lang == "ru" }

  /// The forms a counted word has in [lang]: English one and other; Russian one, few, many and other (its other for
  /// fractions); any other language other alone.
  public static func forms(_ lang: String?) -> [String] {
    switch lang {
    case "en": return ["one", "other"]
    case "ru": return ["one", "few", "many", "other"]
    default: return ["other"]
    }
  }

  /// "one", "few", "many" or "other" for [n] in [lang] (CLDR cardinal rules for whole numbers):
  /// English: one for 1, other otherwise. Russian: one for 1, 21, 101…; few for 2–4, 22–24…; many for 0, 5–20,
  /// 25–30, 111… (its other is for fractions only). Any other language, or none: other.
  public static func category(_ n: Int, lang: String?) -> String {
    let i = n.magnitude
    switch lang {
    case "en":
      return i == 1 ? "one" : "other"
    case "ru":
      let d = i % 10, h = i % 100
      if d == 1 && h != 11 { return "one" }
      if (2...4).contains(d) && !(12...14).contains(h) { return "few" }
      return "many"
    default:
      return "other"
    }
  }

  /// [key]'s form for [n] in the words' own language, with {n} filled; "" when the words lack that form.
  public static func word(_ words: [String: String], _ key: String, n: Int) -> String {
    (words["\(key)#\(category(n, lang: words["lang"]))"] ?? "").replacingOccurrences(of: "{n}", with: String(n))
  }
}
