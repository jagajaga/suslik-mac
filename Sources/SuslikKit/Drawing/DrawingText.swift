import CoreText
import Foundation
import Synchronization

/// Text of a drawing: the app's own font, Markdown inside, and lines broken only between words.
public enum DrawingText {
  /// The colour of a run, resolved when it is painted (DrawingPalette).
  static let colorKey = "suslik.drawing.color"
  final class ColorBox: NSObject, Sendable {
    let color: DrawingColor
    init(_ c: DrawingColor) { color = c }
  }

  struct Look: Hashable {
    var size: CGFloat
    var weight: CGFloat = 400
    var italic = false
    var mono = false
    var color: DrawingColor = .text
  }

  // MARK: fonts

  private struct FontKey: Hashable { let size: CGFloat, weight: CGFloat, italic: Bool, mono: Bool }
  private struct Fonts: @unchecked Sendable { var made: [FontKey: CTFont] = [:] }
  private static let fonts = Mutex(Fonts())

  /// The system's font at a CSS weight (400 regular, 600 semibold, 700 bold), as the apps' own text has.
  static func font(_ look: Look) -> CTFont {
    let key = FontKey(size: look.size, weight: look.weight, italic: look.italic, mono: look.mono)
    return fonts.withLock { f in
      if let hit = f.made[key] { return Unchecked(hit) }
      // The system's weights: -1...1, regular 0.
      let steps: [(CGFloat, CGFloat)] = [(100, -0.8), (200, -0.6), (300, -0.4), (400, 0), (500, 0.23), (600, 0.3), (700, 0.4), (800, 0.56), (900, 0.62)]
      let weight = steps.min { abs($0.0 - look.weight) < abs($1.0 - look.weight) }?.1 ?? 0
      let base: CTFont = look.mono
        ? CTFontCreateWithName(".AppleSystemUIFontMonospaced-Regular" as CFString, look.size, nil)
        : CTFontCreateUIFontForLanguage(.system, look.size, nil) ?? CTFontCreateWithName("Helvetica Neue" as CFString, look.size, nil)
      var traits: [CFString: Any] = [kCTFontWeightTrait: weight]
      if look.italic { traits[kCTFontSlantTrait] = 0.07; traits[kCTFontSymbolicTrait] = CTFontSymbolicTraits.traitItalic.rawValue }
      let plain = weight == 0 && !look.italic
      let made = plain ? base : CTFontCreateCopyWithAttributes(base, look.size, nil,
                                                               CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary))
      if f.made.count > 400 { f.made.removeAll() }
      f.made[key] = made
      return Unchecked(made)
    }.value
  }

  /// "600", "bold": a weight as the markup writes it.
  static func weight(_ s: String?) -> CGFloat {
    switch s?.trimmingCharacters(in: .whitespaces).lowercased() {
    case "bold", "bolder": 700
    case "semibold": 600
    case "medium": 500
    case let s?: DrawingNumber.value(s).map { min(900, max(100, ($0 / 100).rounded() * 100)) } ?? 400
    case nil: 400
    }
  }

  static func attributes(_ look: Look) -> [NSAttributedString.Key: Any] {
    [NSAttributedString.Key(kCTFontAttributeName as String): font(look),
     NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
     NSAttributedString.Key(colorKey): ColorBox(look.color)]
  }

  /// One line of plain words.
  static func line(_ s: String, _ look: Look) -> CTLine {
    CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: attributes(look)))
  }

  static func width(_ line: CTLine) -> CGFloat { CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil) - CTLineGetTrailingWhitespaceWidth(line)) }

  /// From one baseline to the next.
  static func lineHeight(_ size: CGFloat) -> CGFloat {
    // Airy for reading, tighter for large words (1.35 up to 17 points, 1.2 from 28).
    let k = min(1, max(0, (size - 17) / 11))
    return size * (1.35 - 0.15 * k)
  }

  // MARK: keeping words whole

  /// Words after a number that belong to it.
  private static func isUnit(_ word: Substring) -> Bool {
    guard let f = word.first else { return false }
    if "₽$€£¥₴₸%‰°№×".contains(f) { return true }
    let letters = word.prefix { $0.isLetter || $0 == "²" || $0 == "³" || $0 == "/" }
    return f.isLetter && letters.count <= 4
  }

  /// [s] with the spaces inside a number, and before its unit, made unbreakable ("22 750 ₽", "27,3 сут").
  static func keepNumbers(_ s: String) -> String {
    guard s.contains(where: \.isNumber), s.contains(" ") else { return s }
    var out = ""
    out.reserveCapacity(s.utf8.count)
    var rest = Substring(s)
    while let space = rest.firstIndex(of: " ") {
      out += rest[..<space]
      let next = rest[rest.index(after: space)...]
      let word = next.prefix { $0 != " " && $0 != "\n" && $0 != "\u{2028}" }
      let before = out.last
      let grouped = before?.isNumber == true && word.prefix { $0.isNumber }.count == 3 && !(word.dropFirst(3).first?.isNumber ?? false)
        && out.reversed().prefix { $0.isNumber }.count <= 3
      let unit = before?.isNumber == true && isUnit(word)
      let sign = before.map { "№§$€£₽≈~±".contains($0) } == true && word.first?.isNumber == true
      out += grouped || unit || sign ? "\u{A0}" : " "
      rest = next
    }
    return out + rest
  }

  // MARK: paragraphs

  /// Something drawn with a line beside its letters.
  enum Mark { case code, strike, link(URL) }

  /// One paragraph ready to be broken at any width: everything measured once.
  final class Paragraph {
    let string: NSAttributedString
    let marker: CTLine?
    let indent: CGFloat
    let marks: [(NSRange, Mark)]
    /// The space above it.
    let above: CGFloat
    private let typesetter: CTTypesetter
    /// Where each UTF-16 unit starts, in points from the line's start; one more for the end.
    private let x: [CGFloat]
    /// The pieces no line breaks inside: where each starts, where its letters end, where the next starts.
    private let words: [(start: Int, end: Int, next: Int, hard: Bool)]
    /// Scripts whose lines Core Text breaks (right to left, and those written without spaces).
    private let complex: Bool

    init(_ s: NSAttributedString, marker: CTLine?, indent: CGFloat, marks: [(NSRange, Mark)], above: CGFloat) {
      string = s; self.marker = marker; self.indent = indent; self.marks = marks; self.above = above
      typesetter = CTTypesetterCreateWithAttributedString(s)
      let u = Array(s.string.utf16)
      var complex = false
      for c in u where (c >= 0x0590 && c <= 0x08FF) || (c >= 0x0E00 && c <= 0x0FFF) || (c >= 0x1000 && c <= 0x109F) || (c >= 0x1780 && c <= 0x17FF)
        || (c >= 0xFB1D && c <= 0xFDFF) || (c >= 0xFE70 && c <= 0xFEFE) { complex = true; break }
      self.complex = complex
      var advance = [CGFloat](repeating: 0, count: u.count + 1)
      for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(s)) as? [CTRun] ?? [] {
        let n = CTRunGetGlyphCount(run)
        guard n > 0 else { continue }
        var sizes = [CGSize](repeating: .zero, count: n)
        var index = [CFIndex](repeating: 0, count: n)
        CTRunGetAdvances(run, CFRange(location: 0, length: 0), &sizes)
        CTRunGetStringIndices(run, CFRange(location: 0, length: 0), &index)
        for g in 0..<n where index[g] >= 0 && index[g] < u.count { advance[index[g]] += sizes[g].width }
      }
      var at: CGFloat = 0
      var x = [CGFloat](repeating: 0, count: u.count + 1)
      for i in 0..<u.count { x[i] = at; at += advance[i] }
      x[u.count] = at
      self.x = x
      words = Paragraph.words(u)
    }

    private static func isSpace(_ c: UInt16) -> Bool { c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || (c >= 0x2000 && c <= 0x200A && c != 0x2007) }
    private static func isLetter(_ c: UInt16) -> Bool { Unicode.Scalar(c).map { $0.properties.isAlphabetic } ?? true }
    private static func isDigit(_ c: UInt16) -> Bool { c >= 0x30 && c <= 0x39 }
    /// Chinese and Japanese: a line may end after any sign.
    private static func isIdeograph(_ c: UInt16) -> Bool { (c >= 0x3040 && c <= 0x30FF) || (c >= 0x3400 && c <= 0x9FFF) }

    private static func words(_ u: [UInt16]) -> [(start: Int, end: Int, next: Int, hard: Bool)] {
      var out: [(start: Int, end: Int, next: Int, hard: Bool)] = []
      var start = 0
      var i = 0
      func letters(before i: Int) -> Int { var n = 0; var j = i - 1; while j >= 0, isLetter(u[j]), n < 3 { n += 1; j -= 1 }; return n }
      func letters(after i: Int) -> Int { var n = 0; var j = i + 1; while j < u.count, isLetter(u[j]), n < 3 { n += 1; j += 1 }; return n }
      while i < u.count {
        let c = u[i]
        if c == 0x2028 { out.append((start, i, i + 1, true)); start = i + 1; i += 1; continue }
        if isSpace(c) {
          var j = i
          while j < u.count, isSpace(u[j]) { j += 1 }
          out.append((start, i, j, false))
          start = j; i = j
          continue
        }
        // A long compound may break after its hyphen ("туда-обратно"), never a short ending or a number ("3-я", "α2δ-").
        let hyphen = (c == 0x2D || c == 0x2010) && letters(before: i) == 3 && letters(after: i) == 3
        // A dash between words without spaces; not one between numbers ("0–90").
        let dash = (c == 0x2013 || c == 0x2014) && i > start && i + 1 < u.count && !(isDigit(u[i - 1]) && isDigit(u[i + 1])) && !isSpace(u[i + 1])
          && letters(before: i) == 3 && letters(after: i) == 3
        let cjk = isIdeograph(c) && i + 1 < u.count && isIdeograph(u[i + 1])
        if hyphen || dash || cjk { out.append((start, i + 1, i + 1, false)); start = i + 1 }
        i += 1
      }
      if start < u.count { out.append((start, u.count, u.count, false)) }
      return out
    }

    /// On one line (a `<br>` still breaks it).
    lazy var natural: CGFloat = {
      var widest: CGFloat = 0
      var from = 0
      for (i, w) in words.enumerated() where w.hard || i == words.count - 1 { widest = max(widest, x[w.end] - x[from]); from = w.next }
      return ceil(widest) + indent
    }()

    /// Its longest word.
    lazy var longest: CGFloat = ceil(words.reduce(0) { max($0, x[$1.end] - x[$1.start]) }) + indent

    /// The lines at [width]; a word longer than it takes a line of its own, and is broken only when [force] says so.
    func lines(_ width: CGFloat, force: Bool = false) -> [CFRange] {
      let room = max(1, width - indent) + 0.5
      if complex { return broken(0, string.length, room) }
      var out: [CFRange] = []
      var i = 0
      while i < words.count {
        let from = words[i].start
        var j = i
        while !words[j].hard, j + 1 < words.count, x[words[j + 1].end] - x[from] <= room { j += 1 }
        if force, j == i, x[words[i].end] - x[from] > room { out += broken(from, words[i].end, room) }
        else { out.append(CFRange(location: from, length: words[j].end - from)) }
        i = j + 1
      }
      return out
    }

    /// Core Text's own lines (inside a word when one does not fit).
    private func broken(_ from: Int, _ to: Int, _ room: CGFloat) -> [CFRange] {
      var out: [CFRange] = []
      var at = from
      while at < to, out.count < 4000 {
        let n = min(to - at, max(1, CTTypesetterSuggestLineBreak(typesetter, at, Double(room))))
        out.append(CFRange(location: at, length: n))
        at += n
      }
      return out
    }

    func line(_ r: CFRange) -> CTLine { CTTypesetterCreateLine(typesetter, r) }
  }

  // MARK: Markdown

  /// A `<text>`'s words as paragraphs: blank lines part them, list items hang on their markers, everything else flows.
  static func paragraphs(_ raw: String, _ look: Look) -> [Paragraph] {
    var out: [Paragraph] = []
    var flowing: [String] = []
    func add(_ s: String, marker: String? = nil) {
      let (string, marks) = styled(keepNumbers(s), look)
      guard string.length > 0 else { return }
      var line: CTLine?
      var indent: CGFloat = 0
      if let marker {
        var l = look
        l.color = look.color == .text ? .muted : look.color
        let made = DrawingText.line(marker, l)
        line = made
        indent = max(look.size * 1.05, ceil(width(made)) + look.size * 0.4)
      }
      let above = out.isEmpty ? 0 : marker != nil ? look.size * 0.2 : look.size * 0.5
      out.append(Paragraph(string, marker: line, indent: indent, marks: marks, above: above))
    }
    func flush() {
      if !flowing.isEmpty { add(flowing.joined(separator: " ")); flowing = [] }
    }
    for l in raw.components(separatedBy: "\n") {
      let t = l.trimmingCharacters(in: .whitespaces)
      if t.isEmpty { flush() }
      else if let item = Markdown.bullet(t) { flush(); add(item, marker: "•") }
      else if let (n, item) = Markdown.numbered(t) { flush(); add(item, marker: "\(n).") }
      else if let (_, h) = Markdown.heading(t) { flush(); add("**\(h)**") }
      else { flowing.append(t) }
    }
    flush()
    return out
  }

  /// Inline Markdown as Core Text attributes.
  static func styled(_ s: String, _ look: Look) -> (NSAttributedString, [(NSRange, Mark)]) {
    // Most words of a drawing have no Markdown in them, and reading it is the slowest step.
    guard s.utf8.contains(where: { "*_`[]~\\<&".utf8.contains($0) }) || s.contains("://") else {
      return (NSAttributedString(string: s, attributes: attributes(look)), [])
    }
    let out = NSMutableAttributedString()
    var marks: [(NSRange, Mark)] = []
    let parsed = Markdown.inline(s)
    for run in parsed.runs {
      var l = look
      var mark: [Mark] = []
      if let i = run.inlinePresentationIntent {
        if i.contains(.stronglyEmphasized) { l.weight = max(700, look.weight) }
        if i.contains(.emphasized) { l.italic = true }
        if i.contains(.code) { l.mono = true; l.size = look.size * 0.92; mark.append(.code) }
        if i.contains(.strikethrough) { mark.append(.strike) }
      }
      if let url = run.link, opens(url) { l.color = .accent; mark.append(.link(url)) }
      let text = String(parsed[run.range].characters)
      let range = NSRange(location: out.length, length: text.utf16.count)
      out.append(NSAttributedString(string: text, attributes: attributes(l)))
      marks += mark.map { (range, $0) }
    }
    return (out, marks)
  }

  /// What a press on a drawing's link may open: the web, mail, a phone number and the app's own places.
  static func opens(_ url: URL) -> Bool { ["https", "http", "mailto", "tel", "suslik"].contains(url.scheme?.lowercased() ?? "") }

  /// Words still being written: up to the last whole one, an emphasis left open closed (so it does not show its
  /// asterisks and then change).
  static func settled(_ s: String) -> String {
    guard let end = s.lastIndex(where: \.isWhitespace) else { return "" }
    var t = String(s[..<end])
    let line = t.components(separatedBy: "\n").last ?? ""
    if let open = line.lastIndex(of: "["), !line[open...].contains(")") { t = String(t.dropLast(line.distance(from: open, to: line.endIndex))) }
    while let last = t.last, last == "*" || last == "_" || last == "`" || last.isWhitespace { t.removeLast() }
    let tail = t.components(separatedBy: "\n").last ?? ""
    if tail.filter({ $0 == "`" }).count % 2 == 1 { return t + "`" }
    let stars = tail.components(separatedBy: "**").count - 1
    if stars % 2 == 1 { t += "**" } else if tail.replacingOccurrences(of: "**", with: "").filter({ $0 == "*" }).count % 2 == 1 { t += "*" }
    return t
  }
}

/// A value crossing into another thread by our own word (Core Text's and Core Graphics' objects do not change).
struct Unchecked<T>: @unchecked Sendable {
  let value: T
  init(_ v: T) { value = v }
}
