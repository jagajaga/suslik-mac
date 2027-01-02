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
  case table(MarkdownTable)
  /// A ```view (or ```svg) block: drawn, never shown as code (DrawingSource).
  case drawing(DrawingSource)
}

/// A GFM pipe table: a header row, a delimiter row (`---`, `:--`, `--:`, `:-:`), then rows. Cells keep their inline
/// Markdown (the view styles them); rows are padded or cut to the header's column count.
public struct MarkdownTable: Hashable, Sendable {
  public enum Alignment: Hashable, Sendable { case none, left, center, right }
  public var header: [String]
  public var rows: [[String]]
  public var alignments: [Alignment]

  public init(header: [String], rows: [[String]], alignments: [Alignment]) {
    self.header = header; self.rows = rows; self.alignments = alignments
  }

  public var columns: Int { header.count }

  /// The table as GFM source ("Copy as Markdown"); pipes inside cells escaped.
  public var markdown: String {
    func row(_ cells: [String]) -> String { "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|") }.joined(separator: " | ") + " |" }
    let delim = "|" + alignments.map { a in
      switch a { case .none: " --- |"; case .left: " :--- |"; case .center: " :---: |"; case .right: " ---: |" }
    }.joined()
    return ([row(header), delim] + rows.map(row)).joined(separator: "\n")
  }

  /// Tab-separated plain text (what Numbers and Excel take from the pasteboard).
  public var tsv: String {
    ([header] + rows).map { $0.map { Markdown.plain($0).replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t") }
      .joined(separator: "\n")
  }

  /// Cells of a pipe row: outer pipes dropped, split on unescaped `|`, `\|` kept as `|`.
  static func cells(_ line: String) -> [String] {
    var s = Substring(line.trimmingCharacters(in: .whitespaces))
    if s.hasPrefix("|") { s = s.dropFirst() }
    if s.hasSuffix("|") && !s.hasSuffix("\\|") { s = s.dropLast() }
    var out: [String] = []
    var cur = ""
    var i = s.startIndex
    while i < s.endIndex {
      let c = s[i]
      let next = s.index(after: i)
      if c == "\\", next < s.endIndex, s[next] == "|" { cur.append("|"); i = s.index(after: next); continue }
      if c == "|" { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" } else { cur.append(c) }
      i = next
    }
    out.append(cur.trimmingCharacters(in: .whitespaces))
    return out
  }

  /// The delimiter row's alignments, or nil when [line] is not one for [columns] columns.
  static func delimiter(_ line: String, columns: Int) -> [Alignment]? {
    guard line.contains("-") else { return nil }
    let cs = cells(line)
    guard cs.count == columns else { return nil }
    var out: [Alignment] = []
    for c in cs {
      let core = c.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
      guard !core.isEmpty, core.allSatisfy({ $0 == "-" }) else { return nil }
      let l = c.hasPrefix(":"), r = c.hasSuffix(":")
      out.append(l && r ? .center : r ? .right : l ? .left : .none)
    }
    return out
  }
}

public enum Markdown {
  /// [streaming]: the text is still being written, so its last line may be half of something. A fence just opened shows
  /// nothing until its language stands, and the drawing at the end is a part of one.
  public static func blocks(_ source: String, streaming: Bool = false) -> [MarkdownBlock] {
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
      if t.contains("|"), let next = lines.first, let aligns = MarkdownTable.delimiter(next, columns: MarkdownTable.cells(t).count),
         (t.hasPrefix("|") || next.contains("|")) {
        flush()
        let header = MarkdownTable.cells(t)
        lines = lines.dropFirst()
        var rows: [[String]] = []
        while let l = lines.first, l.contains("|"), !l.trimmingCharacters(in: .whitespaces).isEmpty {
          lines = lines.dropFirst()
          var r = MarkdownTable.cells(l)
          if r.count < header.count { r += Array(repeating: "", count: header.count - r.count) }
          rows.append(Array(r.prefix(header.count)))
        }
        out.append(.table(MarkdownTable(header: header, rows: rows, alignments: aligns)))
      } else if t.hasPrefix("```") {
        flush()
        if streaming, lines.isEmpty { break }
        let lang = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        var code: [String] = []
        var closed = false
        while let l = lines.first {
          lines = lines.dropFirst()
          if l.trimmingCharacters(in: .whitespaces).hasPrefix("```") { closed = true; break }
          code.append(l)
        }
        // The closing fence, one or two of its marks in.
        if streaming, !closed, let last = code.last?.trimmingCharacters(in: .whitespaces), last == "`" || last == "``" { code.removeLast() }
        if let language = DrawingSource.fence(t), DrawingSource.languages.contains(language) {
          out.append(.drawing(DrawingSource(code: code.joined(separator: "\n"), partial: streaming && !closed)))
        } else {
          out.append(.code(language: lang, text: code.joined(separator: "\n")))
        }
      } else if t.isEmpty {
        flush()
      } else if isRule(t) {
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

  /// A line of three or more "-", "*" or "_" (spaces between them allowed).
  static func isRule(_ t: String) -> Bool {
    guard let c = t.first, c == "-" || c == "*" || c == "_" else { return false }
    return t.allSatisfy { $0 == c || $0 == " " } && t.filter { $0 == c }.count >= 3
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

  /// Inline Markdown as plain words (a table cell sorted or copied, a chip's title).
  public static func plain(_ text: String) -> String { String(inline(text).characters) }

  /// One line for the chat list: markdown markers and line breaks removed, a drawing as its title.
  public static func preview(_ text: String, limit: Int = 140) -> String {
    var s = String(inline(words(text)).characters)
    s = s.replacingOccurrences(of: "```", with: "").replacingOccurrences(of: "\n", with: " ")
    while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
    s = s.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s = String(s.drop(while: { $0 == "#" || $0 == " " })) }
    return s.count > limit ? String(s.prefix(limit)) + "…" : s
  }
}
