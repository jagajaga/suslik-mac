import Foundation

/// The app-local words (spec §15.2): the only words the apps keep themselves, for codes the server sends (intent and
/// precision ids, reason, ready and risk codes, component names) and for the few lines no server may write (the
/// approver-state banner, "this card failed verification", the trust-on-first-use warning, the head-behind alarm).
/// From frontdesk/vectors/words.json, shared byte for byte with Android and the server.
public struct LocalWords: Sendable {
  public let lang: String
  let table: [String: String]
  let fallback: [String: String]

  static let all: [String: [String: String]] = {
    guard let v = try? Value.parse(json: LocalWordsData.json), let langs = v["langs"]?.object else { return [:] }
    return langs.compactMapValues { $0.object?.compactMapValues(\.string) }
  }()

  public static var languages: [String] { all.keys.sorted() }

  /// Words the screens need before a vendored words file has them, by key and language: each fails
  /// CirclesWordsGuardTests until it is vendored (re-vendor, then delete it here). None now.
  public static let fallbacks: [String: [String: String]] = [:]

  /// App-local words fd-core is adding to the pack, held here until it is vendored, by key and language: unlike a
  /// fallback, not missing yet; CirclesWordsGuardTests fails once the vendored words.json has one (delete it then).
  public static let pending: [String: [String: String]] = [
    "clock.ahead": ["en": "This device's clock is {minutes} min ahead of the server's. Set the time automatically, then sign again.",
                    "ru": "Часы этого устройства спешат на {minutes} мин. Включите автоматическое время и подпишите ещё раз."],
    "clock.behind": ["en": "This device's clock is {minutes} min behind the server's. Set the time automatically, then sign again.",
                     "ru": "Часы этого устройства отстают на {minutes} мин. Включите автоматическое время и подпишите ещё раз."],
  ]

  /// The words in [lang] (the device's language, when the file has it), English otherwise.
  public init(lang: String = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en") {
    self.lang = Self.all[lang] != nil ? lang : "en"
    table = Self.all[self.lang] ?? [:]
    fallback = Self.all["en"] ?? [:]
  }

  public func has(_ key: String) -> Bool { table[key] != nil || fallback[key] != nil || Self.fallbacks[key] != nil || Self.pending[key] != nil }

  /// The words for [key], placeholders filled from [args] ({person}, {n}, {from}…); "" for a key the file lacks.
  public func callAsFunction(_ key: String, _ args: [String: String] = [:]) -> String {
    var s = table[key] ?? fallback[key] ?? (Self.fallbacks[key] ?? Self.pending[key]).flatMap { $0[lang] ?? $0["en"] } ?? ""
    for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
    return s
  }

  /// A counted word ("<key>#<form>"): its plural form for [n] in these words' language (Plural.word), English's
  /// when this language lacks it, then [args].
  public func callAsFunction(_ key: String, n: Int, _ args: [String: String] = [:]) -> String {
    var s = Plural.word(table, key, n: n)
    if s.isEmpty { s = Plural.word(fallback, key, n: n) }
    for (k, v) in args { s = s.replacingOccurrences(of: "{\(k)}", with: v) }
    return s
  }

  public func intent(_ id: String) -> String { has("intent.\(id)") ? self("intent.\(id)") : self("intent.other") }
  public func precision(_ id: String) -> String { has("precision.\(id)") ? self("precision.\(id)") : id }
  /// A reason code with no entry shows reason.other.
  public func reason(_ code: String, person: String) -> String {
    self(has("reason.\(code)") ? "reason.\(code)" : "reason.other", ["person": person])
  }
  public func ready(_ code: String, person: String) -> String {
    has("ready.\(code)") ? self("ready.\(code)", ["person": person]) : self("reason.other", ["person": person])
  }
  /// A risk code with no entry shows no line (nil).
  /// [n]: the risk's count (its days), for a risk word that comes in plural forms.
  public func risk(_ code: String, _ args: [String: String], n: Int) -> String? {
    let k = "risk.\(code)"
    if has(k) { return self(k, args) }
    return has("\(k)#other") ? self(k, n: n, args) : nil
  }
  public func component(_ name: String) -> String { has("component.\(name)") ? self("component.\(name)") : name }
}
