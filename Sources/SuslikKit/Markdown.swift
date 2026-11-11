import Foundation

/// Bot replies are Markdown. Blocks are split here (code fences, headings, lists, quotes, rules, paragraphs);
/// inline styling (bold, italic, `code`, links) is left to AttributedString's own Markdown parser in the view.
public enum MarkdownBlock: Hashable, Sendable {
  case paragraph(String)
  case heading(level: Int, text: String)
  case code(language: String, text: String)
  case bullet(items: [String])
  case numbered(start: Int, items: [String])
  case quote(String)
  case rule
}

public enum Markdown {
  public static func blocks(_ source: String) -> [MarkdownBlock] {
    var out: [MarkdownBlock] = []
    var para: [String] = []
    var bullets: [String] = []
    var numbers: [String] = []
    var numberStart = 1
    var quote: [String] = []
    var lines = source.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")[...]

    func flush() {
      if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
      if !bullets.isEmpty { out.append(.bullet(items: bullets)); bullets = [] }
      if !numbers.isEmpty { out.append(.numbered(start: numberStart, items: numbers)); numbers = [] }
      if !quote.isEmpty { out.append(.quote(quote.joined(separator: "\n"))); quote = [] }
    }

    while let line = lines.first {
      lines = lines.dropFirst()
      let t = line.trimmingCharacters(in: .whitespaces)
      if t.hasPrefix("```") {
        flush()
        let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        var code: [String] = []
        while let l = lines.first {
          lines = lines.dropFirst()
          if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { break }
          code.append(l)
        }
        out.append(.code(language: lang, text: code.joined(separator: "\n")))
      } else if t.isEmpty {
        flush()
      } else if t == "---" || t == "***" || t == "___" {
        flush(); out.append(.rule)
      } else if let h = heading(t) {
        flush(); out.append(.heading(level: h.0, text: h.1))
      } else if let item = bullet(t) {
        if !para.isEmpty || !numbers.isEmpty || !quote.isEmpty { flush() }
        bullets.append(item)
      } else if let n = numbered(t) {
        if !para.isEmpty || !bullets.isEmpty || !quote.isEmpty { flush() }
        if numbers.isEmpty { numberStart = n.0 }
        numbers.append(n.1)
      } else if t.hasPrefix(">") {
        if !para.isEmpty || !bullets.isEmpty || !numbers.isEmpty { flush() }
        quote.append(String(t.dropFirst()).trimmingCharacters(in: .whitespaces))
      } else {
        if !bullets.isEmpty || !numbers.isEmpty || !quote.isEmpty { flush() }
        para.append(line)
      }
    }
    flush()
    return out
  }

  static func heading(_ t: String) -> (Int, String)? {
    let hashes = t.prefix(while: { $0 == "#" }).count
    guard (1...6).contains(hashes), t.dropFirst(hashes).first == " " else { return nil }
    return (hashes, String(t.dropFirst(hashes + 1)))
  }

  static func bullet(_ t: String) -> String? {
    for p in ["- ", "* ", "• ", "+ "] where t.hasPrefix(p) { return String(t.dropFirst(p.count)) }
    return nil
  }

  static func numbered(_ t: String) -> (Int, String)? {
    let digits = t.prefix(while: \.isNumber)
    guard !digits.isEmpty, digits.count < 4, let n = Int(digits) else { return nil }
    let rest = t.dropFirst(digits.count)
    guard rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
    return (n, String(rest.dropFirst(2)))
  }

  /// Inline Markdown as AttributedString (bold, italic, code, links); plain text when it does not parse.
  public static func inline(_ text: String) -> AttributedString {
    let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                       failurePolicy: .returnPartiallyParsedIfPossible)
    return (try? AttributedString(markdown: text, options: opts)) ?? AttributedString(text)
  }

  /// One line for the chat list: markdown markers and line breaks removed.
  public static func preview(_ text: String, limit: Int = 140) -> String {
    var s = String(inline(text).characters)
    s = s.replacingOccurrences(of: "```", with: "").replacingOccurrences(of: "\n", with: " ")
    while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
    s = s.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s = String(s.drop(while: { $0 == "#" || $0 == " " })) }
    return s.count > limit ? String(s.prefix(limit)) + "…" : s
  }
}
