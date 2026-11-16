import AppKit
import SuslikKit

extension NSAttributedString.Key {
  /// A table of a MessageDocument (its DocumentLinks key): the right-click menu copies or opens it.
  static let suslikTable = NSAttributedString.Key("suslikTable")
}

/// The message's own links (Open Table, Open in Window): `suslik-internal://table/<key>`, `suslik-internal://code/<key>`.
/// The key is the content's hash, so the same message builds the same document (the text view keeps its selection).
enum DocumentLinks {
  static let scheme = "suslik-internal"
  /// Written while documents are built (off the main thread, for the chat list), read when a link is clicked.
  private static let lock = NSLock()
  nonisolated(unsafe) private static var _tables: [String: MarkdownTable] = [:]
  nonisolated(unsafe) private static var _codes: [String: (language: String, code: String)] = [:]
  static var tables: [String: MarkdownTable] {
    get { lock.withLock { _tables } }
    set { lock.withLock { _tables = newValue } }
  }
  static var codes: [String: (language: String, code: String)] {
    get { lock.withLock { _codes } }
    set { lock.withLock { _codes = newValue } }
  }

  static func key(_ s: String) -> String {
    var h: UInt64 = 1469598103934665603
    for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
    return String(h, radix: 36)
  }

  static func table(_ t: MarkdownTable) -> URL {
    let k = key(t.markdown)
    lock.withLock { _tables[k] = t }
    return URL(string: "\(scheme)://table/\(k)")!
  }

  static func code(language: String, code: String) -> URL {
    let k = key(language + "\n" + code)
    lock.withLock { _codes[k] = (language, code) }
    return URL(string: "\(scheme)://code/\(k)")!
  }

  /// Opens one of these; false for any other link.
  @MainActor static func open(_ url: URL) -> Bool {
    guard url.scheme == scheme else { return false }
    let k = url.lastPathComponent
    switch url.host {
    case "table": if let t = tables[k] { TableWindow.open(t) }
    case "code": if let c = codes[k] { CodeWindow.open(language: c.language, code: c.code) }
    default: break
    }
    return true
  }

  /// Long enough that wrapping in the chat loses its shape.
  static func isLong(_ code: String) -> Bool {
    let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
    return lines.count > 30 || lines.contains { $0.count > 72 }
  }

  /// A small link line under a block: "⧉ Open Table" in the accent colour.
  static func linkLine(_ title: String, symbol: String, url: URL, font: NSFont) -> NSAttributedString {
    let small = NSFont.systemFont(ofSize: font.pointSize * 0.9)
    let p = NSMutableParagraphStyle()
    p.paragraphSpacing = 8
    let out = NSMutableAttributedString()
    if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: small.pointSize, weight: .regular)) {
      let a = NSTextAttachment()
      a.image = img
      a.bounds = NSRect(x: 0, y: small.descender + 1, width: img.size.width, height: img.size.height)
      out.append(NSAttributedString(attachment: a))
      out.append(NSAttributedString(string: " "))
    }
    out.append(NSAttributedString(string: title))
    out.addAttributes([.font: small, .link: url, .paragraphStyle: p, .foregroundColor: NSColor.controlAccentColor],
                      range: NSRange(location: 0, length: out.length))
    return out
  }
}

/// A Markdown table inside a MessageDocument (owner, 2026-11-11: "fix monospace things, they always поехавшие"): real
/// columns (an NSTextTable, so a selection runs through it with the rest of the message) when they fit the width;
/// otherwise each row stacked ("Header: value") with Open Table for the whole of it.
enum DocumentTable {
  static let padX: CGFloat = 7, padY: CGFloat = 3

  static func build(_ t: MarkdownTable, font: NSFont, color: NSColor, width: CGFloat) -> NSAttributedString {
    let bold = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(.bold), size: font.pointSize) ?? font
    let digits = NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .regular)
    let boldDigits = NSFont.monospacedDigitSystemFont(ofSize: font.pointSize, weight: .bold)
    func cellFont(header: Bool, column c: Int) -> NSFont {
      let right = c < t.alignments.count && t.alignments[c] == .right
      return header ? (right ? boldDigits : bold) : (right ? digits : font)
    }
    func cell(_ s: String, header: Bool, column c: Int, paragraph: NSMutableParagraphStyle? = nil) -> NSAttributedString {
      SelectableText.attributed(Markdown.inline(s), font: cellFont(header: header, column: c), color: color, paragraph: paragraph)
    }
    // Each column as wide as its widest cell (on one line).
    var widths = Array(repeating: CGFloat(0), count: t.columns)
    for (r, row) in ([t.header] + t.rows).enumerated() {
      for c in 0..<t.columns { widths[c] = max(widths[c], ceil(cell(c < row.count ? row[c] : "", header: r == 0, column: c).size().width) + 2) }
    }
    let total = widths.reduce(0, +) + CGFloat(t.columns) * padX * 2
    let key = DocumentLinks.key(t.markdown)
    _ = DocumentLinks.table(t)
    let out = width > 0 && total > width - 4 ? stacked(t, font: font, bold: bold, color: color) : columns(t, widths: widths, cell: cell)
    out.addAttribute(.suslikTable, value: key, range: NSRange(location: 0, length: out.length))
    return out
  }

  private static func columns(_ t: MarkdownTable, widths: [CGFloat],
                              cell: (String, Bool, Int, NSMutableParagraphStyle?) -> NSAttributedString) -> NSMutableAttributedString {
    let table = NSTextTable()
    table.numberOfColumns = t.columns
    table.layoutAlgorithm = .automaticLayoutAlgorithm
    table.collapsesBorders = true
    table.hidesEmptyCells = false
    let out = NSMutableAttributedString()
    let rows = [t.header] + t.rows
    for (r, row) in rows.enumerated() {
      for c in 0..<t.columns {
        let b = NSTextTableBlock(table: table, startingRow: r, rowSpan: 1, startingColumn: c, columnSpan: 1)
        b.setContentWidth(widths[c], type: .absoluteValueType)
        b.setWidth(padX, type: .absoluteValueType, for: .padding, edge: .minX)
        b.setWidth(padX, type: .absoluteValueType, for: .padding, edge: .maxX)
        b.setWidth(padY, type: .absoluteValueType, for: .padding, edge: .minY)
        b.setWidth(padY + 1, type: .absoluteValueType, for: .padding, edge: .maxY)
        // A rule under the header, a fainter one between rows (as a table in Notes).
        if r < rows.count - 1 {
          b.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
          b.setBorderColor(NSColor(white: 0.5, alpha: r == 0 ? 0.25 : 0.12), for: .maxY)
        }
        // Mid greys, as the code block: the text system draws the blocks outside the view's appearance, and the separator
        // and label colours came out as light ones in dark (black lines, no header band).
        if r == 0 { b.backgroundColor = NSColor(white: 0.5, alpha: 0.08) }
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        p.textBlocks = [b]
        let a = c < t.alignments.count ? t.alignments[c] : .none
        p.alignment = a == .right ? .right : a == .center ? .center : .natural
        let s = NSMutableAttributedString(attributedString: cell(c < row.count ? row[c] : "", r == 0, c, p))
        if s.length == 0 { s.append(NSAttributedString(string: " ", attributes: [.paragraphStyle: p])) }
        // Every cell is its own paragraph; the last one is ended by whatever follows the table.
        let last = r == rows.count - 1 && c == t.columns - 1
        if !last { s.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: p])) }
        out.append(s)
      }
    }
    // Space after the table: the last cell's paragraph spacing.
    if out.length > 0, let p = (out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle {
      p.paragraphSpacing = 8
      var range = NSRange()
      _ = out.attribute(.paragraphStyle, at: out.length - 1, effectiveRange: &range)
      out.addAttribute(.paragraphStyle, value: p, range: range)
    }
    return out
  }

  private static func stacked(_ t: MarkdownTable, font: NSFont, bold: NSFont, color: NSColor) -> NSMutableAttributedString {
    let out = NSMutableAttributedString()
    for (r, row) in t.rows.enumerated() {
      if out.length > 0 { out.append(NSAttributedString(string: "\n")) }
      let title = NSMutableParagraphStyle()
      title.lineSpacing = 2
      title.paragraphSpacing = 2
      title.paragraphSpacingBefore = r == 0 ? 0 : 8
      out.append(SelectableText.attributed(Markdown.inline(row.first ?? ""), font: bold, color: color, paragraph: title))
      for c in 1..<max(1, t.columns) where c < row.count && !row[c].isEmpty {
        out.append(NSAttributedString(string: "\n"))
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 2
        p.paragraphSpacing = 1
        p.firstLineHeadIndent = 12
        p.headIndent = 12
        var line = AttributedString(Markdown.plain(t.header[c]) + ": ")
        line.swiftUI.foregroundColor = .secondary
        out.append(SelectableText.attributed(line + Markdown.inline(row[c]), font: font, color: color, paragraph: p))
      }
    }
    out.append(NSAttributedString(string: "\n"))
    out.append(DocumentLinks.linkLine(String(localized: "Open Table"), symbol: "tablecells", url: DocumentLinks.table(t), font: font))
    return out
  }
}
