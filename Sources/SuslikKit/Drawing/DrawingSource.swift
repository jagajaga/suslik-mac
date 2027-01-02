import Foundation

// feature: chat.markdown
/// A drawing inside an answer: a fenced block with the language `view` (boxes that lay themselves out, text, icons, free
/// drawing) or `svg` (one bare `<svg>`), as the bot wrote it. Both apps draw it natively from the same model: parser
/// (DrawingParser), layout (DrawingLayout) and the list of what to paint (Drawing), all here; the apps only paint it.
/// It is text a model wrote: nothing in it runs, loads or opens by itself, and its code is never shown.
public struct DrawingSource: Hashable, Sendable {
  public let code: String
  /// Still being written: what is complete so far is drawn, and what could still move is held back.
  public let partial: Bool

  public init(code: String, partial: Bool = false) { self.code = code; self.partial = partial }

  /// The languages of a drawing's fence.
  public static let languages: Set<String> = ["view", "svg"]

  /// What it shows, in the bot's words (`<title>`), one line; empty without one.
  public var title: String { DrawingSource.title(of: code) }

  /// The drawing where nothing can be drawn (copy, search, previews, notifications): its title in brackets, or nothing.
  public var words: String { title.isEmpty ? "" : "[\(title)]" }

  /// The gateway's rule (answer-text.js blockTitle), so every place says the same words.
  static func title(of code: String) -> String {
    guard let open = code.range(of: "<title(?=[\\s>])", options: [.regularExpression, .caseInsensitive]),
          let from = code[open.upperBound...].firstIndex(of: ">"),
          let close = code.range(of: "</title", options: .caseInsensitive, range: from..<code.endIndex) else { return "" }
    var s = String(code[code.index(after: from)..<close.lowerBound].prefix(2000))
    s = s.replacingOccurrences(of: "</?[A-Za-z][^<>]*>", with: " ", options: .regularExpression)
    s = DrawingParser.decode(s).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    return s.count > 200 ? String(s.prefix(199)).trimmingCharacters(in: .whitespaces) + "…" : s
  }

  /// The language named by a fence line ("```view", "``` SVG title=x"), lower-cased; nil when the line opens none.
  static func fence(_ line: String) -> String? {
    let t = line.trimmingCharacters(in: .whitespaces)
    guard t.hasPrefix("```") else { return nil }
    let rest = t.drop { $0 == "`" }
    guard !rest.contains("`") else { return nil }
    return rest.trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace }.lowercased()
  }
}

public extension Markdown {
  /// [text] with each drawing as its words (`[title]`, or nothing): what is copied, searched, quoted, previewed and
  /// announced. Everything else stays as it is. The exported Markdown keeps the drawings.
  static func words(_ text: String) -> String {
    guard text.contains("```") else { return text }
    let lines = text.components(separatedBy: "\n")
    var out: [String] = []
    var i = 0
    while i < lines.count {
      guard let language = DrawingSource.fence(lines[i]) else { out.append(lines[i]); i += 1; continue }
      var end = i + 1
      while end < lines.count, !lines[end].trimmingCharacters(in: .whitespaces).hasPrefix("```") { end += 1 }
      if DrawingSource.languages.contains(language) {
        let words = DrawingSource(code: lines[(i + 1)..<max(i + 1, end)].joined(separator: "\n")).words
        if !words.isEmpty {
          out.append(words)
        } else if out.last.map({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? true {
          // No gap where it was.
          while end + 1 < lines.count, lines[end + 1].trimmingCharacters(in: .whitespaces).isEmpty { end += 1 }
        }
      } else {
        out.append(contentsOf: lines[i...min(end, lines.count - 1)])
      }
      i = end + 1
    }
    return out.joined(separator: "\n")
  }
}
