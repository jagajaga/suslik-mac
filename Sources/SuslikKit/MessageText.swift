import Foundation

/// One part of a message read as one document (the iPhone's Select Text draws these in a single text view, as the
/// Mac's MessageDocument draws the same blocks in its AppKit text): a selection runs across all of them.
public enum DocumentPart: Hashable, Sendable {
  case picture(Attachment)
  case heading(level: Int, text: String)
  case paragraph(String)
  /// One item of a list: its marker ("•", "3."), the list's widest marker (the hanging indent), whether it ends the list.
  case item(marker: String, widest: String, text: String, last: Bool)
  case quote(String)
  case code(language: String, text: String)
  case table(MarkdownTable)
  case rule
  case drawing(DrawingSource)
}

/// A whole message as one document: its pictures first, then every Markdown block in order (each list item a part).
/// Text keeps its inline Markdown (the view styles it).
public enum MessageText {
  public static func parts(_ text: String, pictures: [Attachment] = []) -> [DocumentPart] {
    var out: [DocumentPart] = pictures.filter { $0.isImage && !$0.missing }.map { DocumentPart.picture($0) }
    for block in Markdown.blocks(text) {
      switch block {
      case .paragraph(let s):
        out.append(.paragraph(s))
      case .heading(let level, let s):
        out.append(.heading(level: level, text: s))
      case .bullet(let items):
        for (i, s) in items.enumerated() { out.append(.item(marker: "•", widest: "•", text: s, last: i == items.count - 1)) }
      case .numbered(let start, let items):
        let widest = "\(start + items.count - 1)."
        for (i, s) in items.enumerated() { out.append(.item(marker: "\(start + i).", widest: widest, text: s, last: i == items.count - 1)) }
      case .quote(let s):
        out.append(.quote(s))
      case .code(let language, let code):
        out.append(.code(language: language, text: code))
      case .table(let t):
        out.append(.table(t))
      case .rule:
        out.append(.rule)
      case .drawing(let d):
        out.append(.drawing(d))
      }
    }
    return out
  }

  /// The document's words, plain (Copy and Share with nothing selected): a blank line between blocks, items of one
  /// list on lines of their own, tables tab-separated, code as it is. Pictures have no words.
  public static func plain(_ parts: [DocumentPart]) -> String {
    var out = ""
    var inList = false
    for part in parts {
      var words = ""
      var item = false
      var endsList = false
      switch part {
      case .picture:
        continue
      case .heading(_, let s):
        words = Markdown.plain(s)
      case .paragraph(let s):
        words = Markdown.plain(s)
      case .item(let marker, _, let s, let last):
        words = marker + " " + Markdown.plain(s)
        item = true
        endsList = last
      case .quote(let s):
        words = Markdown.plain(s)
      case .code(_, let code):
        words = code
      case .table(let t):
        words = t.tsv
      case .rule:
        words = "—"
      case .drawing(let d):
        words = d.words
        if words.isEmpty { continue }
      }
      if !out.isEmpty { out += item && inList ? "\n" : "\n\n" }
      out += words
      inList = item && !endsList
    }
    return out
  }
}
