import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit

/// Counts read right in both languages: "1 meeting", "2 meetings"; "1 встреча", "2 встречи", "5 встреч". A count in the
/// app's own words goes through the string catalog (`String(localized: "\(n) meetings")`, `Text("\(n) meetings")`), whose
/// entry varies by plural in English and Russian; English-only text (the demo's stand-in server data, log lines) says
/// it with EnglishCount. Found as "1 meetings" under a vault note's title.
@Suite struct PluralGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// English plurals a count stands before ("3 meetings").
  static let nouns: Set<String> = Set("""
    meetings notes chats messages files people sources photos comments members days hours minutes seconds weeks months years
    times items rows lines voices places entries emails memories suggestions notifications tasks ties circles words segments
    results replies links cards tools servers matches issues facts episodes topics transcripts recordings scopes samples
    summaries characters contacts questions answers pictures images attachments folders steps calls devices keys secrets
    updates changes persons speakers participants mentions pages documents groups accounts skills attempts
    conversations conversation-days
    """.split(whereSeparator: \.isWhitespace).map(String.init))

  /// Calls whose first argument, a string literal, is looked up in the string catalog.
  static let localizing: Set<String> = ["String(localized:", "Text", "Label", "Button", "Toggle", "Section", "Menu", "Picker", "LocalizedStringKey",
                                        "LocalizedStringResource", "help", "navigationTitle", "confirmationDialog", "alert", "accessibilityLabel",
                                        "ContentUnavailableView", "Link"]
  /// Calls that write for the developer, not for him: no plural needed.
  static let logging: Set<String> = ["print", "NSLog", "Screenshots.log"]

  // MARK: the code

  /// No count followed by a noun is written straight into a string the app shows; each one in the app's words is in
  /// the catalog (where `catalogCountsVaryByPlural` checks it).
  @Test func countsInTheCodeGoThroughTheCatalog() throws {
    let catalog = Self.catalog
    #expect(catalog.count > 500)
    var raw: [String] = [], missing: [String] = []
    var seen = 0
    for file in Self.files() {
      let src = try String(contentsOf: file, encoding: .utf8)
      for lit in Self.literals(in: src) {
        guard Self.countedNoun(lit.text) else { continue }
        seen += 1
        let at = "\(file.lastPathComponent):\(lit.line): \(lit.text)"
        if Self.logging.contains(lit.callee) { continue }
        if lit.localized {
          if Self.keys(for: lit.text).first(where: { catalog[$0] != nil }) == nil { missing.append(at) }
        } else {
          raw.append(at)
        }
      }
    }
    #expect(seen > 40, "the scan found only \(seen) counts: is it still reading the sources?")
    #expect(raw.isEmpty, """
      A count written straight into a string reads "1 meetings" and is never Russian. Say it through the catalog \
      (String(localized: "\\(n) meetings")) or, for English-only text, EnglishCount.of(n, "meeting"):
      \(raw.joined(separator: "\n"))
      """)
    #expect(missing.isEmpty, "Not in Localizable.xcstrings (run scripts/strings.sh):\n\(missing.joined(separator: "\n"))")
  }

  /// Every catalog entry where a count stands before a word varies by plural for that count, in English (one, other)
  /// and in Russian (one, few, many), and its English singular is singular.
  @Test func catalogCountsVaryByPlural() throws {
    var wrong: [String] = []
    var counted = 0
    for (key, value) in Self.catalog {
      let locs = (value as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
      for lang in ["en", "ru"] {
        let loc = locs[lang] as? [String: Any]
        guard lang == "en" || loc != nil else { continue }
        let form = Self.form(loc, key: lang == "en" ? key : nil)
        for (arg, word) in Self.counts(in: form.text, lang: lang) {
          counted += 1
          let covered = form.subs.keys.contains(arg) || (form.plural != nil && Self.args(in: form.text).count == 1)
          if !covered { wrong.append("\(lang) «\(key)»: argument \(arg) before «\(word)» does not vary by plural") }
        }
        // The forms themselves: the English "one" is singular; the Russian has all four.
        for forms in Array(form.subs.values) + [form.plural].compactMap({ $0 }) {
          if lang == "en", let one = forms["one"], !Self.counts(in: one, lang: "en").isEmpty {
            wrong.append("en «\(key)»: the singular «\(one)» has a plural noun")
          }
          if lang == "ru", !["one", "few", "many", "other"].allSatisfy({ forms[$0] != nil }) { wrong.append("ru «\(key)»: missing plural forms \(forms.keys.sorted())") }
        }
      }
    }
    #expect(counted > 60)
    #expect(wrong.isEmpty, "\(wrong.sorted().joined(separator: "\n"))")
  }

  /// The compiled catalog (the one Suslik.app carries) says them right: English and Russian forms for the numbers
  /// each rule turns on, for a plain count and for one inside a sentence with two.
  @Test func theCompiledCatalogSaysThemRight() throws {
    let en = try Self.lproj("en"), ru = try Self.lproj("ru")
    func s(_ b: Bundle, _ lang: String, _ v: String.LocalizationValue) -> String { String(localized: v, bundle: b, locale: Locale(identifier: lang)) }
    let meetingsEn = [1: "1 meeting", 2: "2 meetings", 5: "5 meetings", 21: "21 meetings"]
    let meetingsRu = [1: "1 встреча", 2: "2 встречи", 5: "5 встреч", 11: "11 встреч", 21: "21 встреча", 22: "22 встречи"]
    for (n, want) in meetingsEn { #expect(s(en, "en", "\(n) meetings") == want) }
    for (n, want) in meetingsRu { #expect(s(ru, "ru", "\(n) meetings") == want) }
    #expect(s(en, "en", "\(1) meetings in \(1) places") == "1 meeting in 1 place")
    #expect(s(en, "en", "\(3) meetings in \(2) places") == "3 meetings in 2 places")
    #expect(s(ru, "ru", "\(5) meetings in \(1) places") == "5 встреч в 1 месте")
    #expect(s(ru, "ru", "\(2) meetings in \(3) places") == "2 встречи в 3 местах")
    #expect(s(en, "en", "Could not rename \(1) of \(1) chats") == "Could not rename 1 of 1 chat")
    #expect(s(en, "en", "Could not rename \(2) of \(5) chats") == "Could not rename 2 of 5 chats")
    #expect(s(ru, "ru", "\(1) files didn't fit: a message holds up to \(20). Resend to send them as the next one")
            == "1 файл не поместился: в сообщении не больше 20. Отправьте их снова следующим сообщением")
    #expect(s(en, "en", "\(1) files didn't fit: a message holds up to \(20). Resend to send them as the next one")
            == "1 file didn't fit: a message holds up to 20. Resend to send them as the next one")
    #expect(s(en, "en", "\(1) steps") == "1 step" && s(ru, "ru", "\(5) steps") == "5 шагов")
  }

  // MARK: reading the code

  static func files() -> [URL] {
    ["Sources/Suslik", "Sources/SuslikUI", "Sources/SuslikKit"].flatMap { dir -> [URL] in
      let e = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
      return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }
  }

  struct Literal { let text: String; let line: Int; let callee: String; let localized: Bool }

  /// Every one-line string literal in [src], also those inside another's interpolation, with the call it is the first
  /// argument of: `Text(n == 1 ? "a" : "b")` → both "Text", localized; `"x \(f("y"))"` → "y" in an interpolation, not.
  static func literals(in src: String) -> [Literal] {
    let c = Array(src.unicodeScalars)
    var out: [Literal] = []
    var opens: [Int] = []  // open parentheses (index), innermost last; an interpolation's is its backslash's index + 1
    var i = 0
    var lineStarts = [0]
    for (k, ch) in c.enumerated() where ch == "\n" { lineStarts.append(k + 1) }
    func line(_ at: Int) -> Int { (lineStarts.lastIndex { $0 <= at } ?? 0) + 1 }
    /// The call whose parenthesis is at [p] ("Text", "String(localized:", "Screenshots.log"), and whether the literal at
    /// [at] is its first argument, alone or as a branch of a ternary.
    func call(_ at: Int) -> (String, Bool) {
      guard let p = opens.last else { return ("", false) }
      if p > 0 && c[p - 1] == "\\" { return ("\\(", false) }
      var s = p
      while s > 0, CharacterSet.alphanumerics.contains(c[s - 1]) || c[s - 1] == "_" || c[s - 1] == "." { s -= 1 }
      var name = String(String.UnicodeScalarView(c[s..<p]))
      name = name.hasSuffix("Screenshots.log") ? "Screenshots.log" : String(name.split(separator: ".").last ?? "")
      var between = String(String.UnicodeScalarView(c[(p + 1)..<at]))
      between = between.replacingOccurrences(of: #""([^"\\]|\\.)*""#, with: "\"\"", options: .regularExpression)
      if name == "String" {
        guard between.hasPrefix("localized:") else { return (name, false) }
        name = "String(localized:"; between.removeFirst("localized:".count)
      }
      let first = !between.contains(",") && !between.contains("+") && !between.contains("(")
      let onlyTernary = between.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || between.contains("?")
      return (name, localizing.contains(name) && first && onlyTernary)
    }
    func literal() {  // c[i] == "\"", not """
      let start = i
      let (callee, localized) = call(start)
      i += 1
      var text = ""
      while i < c.count, c[i] != "\n" {
        if c[i] == "\\", i + 1 < c.count, c[i + 1] == "(" {
          let interp = i + 1
          text += "\\("
          opens.append(interp)
          i += 2
          let from = i
          code(until: interp)
          text += String(String.UnicodeScalarView(c[from..<min(i, c.count)]))
          continue
        }
        if c[i] == "\\", i + 1 < c.count { text.unicodeScalars.append(c[i]); text.unicodeScalars.append(c[i + 1]); i += 2; continue }
        if c[i] == "\"" { i += 1; out.append(Literal(text: text, line: line(start), callee: callee, localized: localized)); return }
        text.unicodeScalars.append(c[i]); i += 1
      }
    }
    /// Code up to the parenthesis that closes the one at [until] (an interpolation), or to the end.
    func code(until: Int?) {
      while i < c.count {
        let ch = c[i]
        if ch == "#", i + 1 < c.count, c[i + 1] == "\"" {   // a raw literal (#"…"#, #"""…"""#): no interpolation to read
          i += 2
          while i + 1 < c.count, !(c[i] == "\"" && c[i + 1] == "#") { i += 1 }
          i += 2; continue
        }
        if ch == "\"" {
          if i + 2 < c.count, c[i + 1] == "\"", c[i + 2] == "\"" {   // a multi-line literal: skipped
            i += 3
            while i + 2 < c.count, !(c[i] == "\"" && c[i + 1] == "\"" && c[i + 2] == "\"") { i += 1 }
            i += 3; continue
          }
          literal(); continue
        }
        if ch == "/", i + 1 < c.count, c[i + 1] == "/" { while i < c.count, c[i] != "\n" { i += 1 }; continue }
        if ch == "/", i + 1 < c.count, c[i + 1] == "*" {
          i += 2
          while i + 1 < c.count, !(c[i] == "*" && c[i + 1] == "/") { i += 1 }
          i += 2; continue
        }
        if ch == "(" { opens.append(i) }
        if ch == ")" {
          let closed = opens.popLast()
          i += 1
          if let until, closed == until { return }
          continue
        }
        i += 1
      }
    }
    code(until: nil)
    return out
  }

  /// Whether a top-level interpolation in [text] stands before a counted noun: `\(n) meetings`, `\(n) other voices`.
  static func countedNoun(_ text: String) -> Bool {
    for r in interpolations(text) {
      let rest = text[r.upperBound...].split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false).map { $0.lowercased() }
      guard rest.first == "" else { continue }   // a space right after the interpolation
      // The noun, or a word and the noun ("other voices"); not one further on ("\(date) (8 days old)").
      let words = rest.dropFirst().prefix(2).map { $0.trimmingCharacters(in: .letters.inverted) }
      guard let first = rest.dropFirst().first, first.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) || ",.:;?!)".unicodeScalars.contains($0) }) else { continue }
      if nouns.contains(words[0]) || (words.count > 1 && first.allSatisfy(\.isLetter) && nouns.contains(words[1])) { return true }
    }
    return false
  }

  /// The ranges of [text]'s top-level `\( … )`.
  static func interpolations(_ text: String) -> [Range<String.Index>] {
    var out: [Range<String.Index>] = []
    var i = text.startIndex
    while let r = text[i...].range(of: "\\(") {
      var depth = 0, j = r.upperBound, quoted = false
      while j < text.endIndex {
        let ch = text[j]
        if ch == "\"" { quoted.toggle() }
        else if !quoted && ch == "(" { depth += 1 }
        else if !quoted && ch == ")" { if depth == 0 { break }; depth -= 1 }
        j = text.index(after: j)
      }
      guard j < text.endIndex else { break }
      out.append(r.lowerBound..<text.index(after: j))
      i = text.index(after: j)
    }
    return out
  }

  /// The catalog keys [text] can be: each interpolation an integer or an object (a string, a date).
  static func keys(for text: String) -> [String] {
    let parts = interpolations(text)
    var plain: [String] = []
    var last = text.startIndex
    for r in parts { plain.append(unescape(String(text[last..<r.lowerBound]))); last = r.upperBound }
    plain.append(unescape(String(text[last...])))
    guard parts.count <= 6 else { return [] }
    return (0..<(1 << parts.count)).map { mask in
      var key = plain[0]
      for k in 0..<parts.count { key += (mask >> k) & 1 == 1 ? "%@" : "%lld"; key += plain[k + 1] }
      return key
    }
  }

  static func unescape(_ s: String) -> String {
    s.replacingOccurrences(of: "%", with: "%%").replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\n", with: "\n")
      .replacingOccurrences(of: "\\t", with: "\t").replacingOccurrences(of: "\\\\", with: "\\")
  }

  // MARK: reading the catalog

  nonisolated(unsafe) static let catalog: [String: Any] = LiveQuickActionsTests.catalog

  /// A language's text: its format, its top-level plural forms, its substitutions (argument → forms).
  struct Form { var text: String; var plural: [String: String]?; var subs: [Int: [String: String]] }

  static func form(_ loc: [String: Any]?, key: String?) -> Form {
    func value(_ u: Any?) -> String? { ((u as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String }
    func forms(_ v: Any?) -> [String: String]? {
      ((v as? [String: Any])?["plural"] as? [String: Any])?.compactMapValues { value($0) }
    }
    let plural = forms(loc?["variations"])
    var subs: [Int: [String: String]] = [:]
    for case let s as [String: Any] in ((loc?["substitutions"] as? [String: Any]) ?? [:]).values {
      if let n = s["argNum"] as? Int, let f = forms(s["variations"]) { subs[n] = f }
    }
    // With plural forms the "other" is the text to read for counts (the key, in English).
    return Form(text: value(loc) ?? plural?["other"] ?? key ?? "", plural: plural, subs: subs)
  }

  /// The format's arguments, numbered as printf does (`%2$lld` is 2; plain ones count on from the last).
  static func args(in format: String) -> [Int] {
    var out: [Int] = [], next = 1
    let spec = /%(?:(\d+)\$)?(#@\w+@|lld|ld|d|@|f|\.\d+f)/
    for m in format.matches(of: spec) {
      if let n = m.output.1.flatMap({ Int($0) }) { out.append(n) } else { out.append(next); next += 1 }
    }
    return out
  }

  /// The integer arguments a word follows: (argument, word). English: a counted noun, up to one word after
  /// ("3 other voices"); Russian: any word but a unit ("3 ч", "5 дн.") or one that joins two numbers ("3 из 5").
  static func counts(in format: String, lang: String) -> [(Int, String)] {
    var out: [(Int, String)] = [], next = 1
    let spec = /%(?:(\d+)\$)?(#@\w+@|lld|ld|d|@|f|arg)( +[^\s%]+)?( +[^\s%]+)?/
    for m in format.replacingOccurrences(of: "%%", with: "").matches(of: spec) {
      let n = m.output.1.flatMap { Int($0) } ?? next
      if m.output.1 == nil, m.output.2 != "arg" { next += 1 }
      guard ["lld", "ld", "d", "arg"].contains(String(m.output.2)) else { continue }
      let words = [m.output.3, m.output.4].compactMap { $0.map { $0.trimmingCharacters(in: .whitespaces) } }
      if lang == "en" {
        if let w = words.first(where: { nouns.contains($0.lowercased().trimmingCharacters(in: .letters.inverted)) }) { out.append((n, w)) }
      } else if let w = words.first, w.unicodeScalars.first.map({ (0x400...0x4FF).contains($0.value) }) == true,
                !w.hasSuffix("."), !["ч", "мин", "с", "МБ", "ГБ", "КБ", "×", "из", "или", "и"].contains(w.trimmingCharacters(in: .punctuationCharacters)) {
        out.append((n, w))
      }
    }
    return out
  }

  /// One language of the compiled catalog in Suslik's resource bundle (as scripts/bundle.sh copies it into the app).
  static func lproj(_ lang: String) throws -> Bundle {
    let path = try #require(Bundle.module.path(forResource: lang, ofType: "lproj"), "no \(lang).lproj in \(Bundle.module.bundlePath)")
    return try #require(Bundle(path: path))
  }
}
