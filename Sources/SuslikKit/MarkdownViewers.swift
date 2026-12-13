import Foundation

/// A reply's code block as both apps' code viewers measure and name it (the Mac's window, the iPhone's sheet).
public enum CodeBlockInfo {
  /// Long enough that wrapping it loses its shape: more than 30 lines, or a line over 72 characters.
  public static func isLong(_ code: String) -> Bool {
    let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
    return lines.count > 30 || lines.contains { $0.count > 72 }
  }

  /// How many lines it has (an empty block is one line).
  public static func lineCount(_ code: String) -> Int {
    code.split(separator: "\n", omittingEmptySubsequences: false).count
  }

  /// The viewer's title: the language the bot named ("Bash"), else "Code".
  public static func title(language: String) -> String {
    language.isEmpty ? String(localized: "Code") : language.capitalized
  }
}

/// How a table viewer sorts a column: numbers by value ("€18,000", "31", "12%"), words by the Finder's order; numbers
/// before words.
public struct TableSortKey: Comparable, Sendable {
  public let text: String
  public let number: Double?

  public init(_ s: String) {
    text = s
    let digits = s.filter { $0.isNumber || $0 == "." || $0 == "-" || $0 == "−" }.replacingOccurrences(of: "−", with: "-")
    number = s.contains(where: \.isNumber) ? Double(digits) : nil
  }

  public static func < (a: TableSortKey, b: TableSortKey) -> Bool {
    if let x = a.number, let y = b.number { return x < y }
    if (a.number == nil) != (b.number == nil) { return a.number != nil }
    return a.text.localizedStandardCompare(b.text) == .orderedAscending
  }
}

extension MarkdownTable {
  /// The rows sorted by [column] (its cells as plain words, TableSortKey), ascending or not; rows that sort the same
  /// keep their order. Nil, or a column the table does not have: the rows as the bot wrote them.
  public func rowsSorted(by column: Int?, ascending: Bool = true) -> [[String]] {
    guard let column, column >= 0, column < columns else { return rows }
    let keys = rows.map { TableSortKey(Markdown.plain(column < $0.count ? $0[column] : "")) }
    let order = rows.indices.sorted { i, j in
      if keys[i] < keys[j] { return ascending }
      if keys[j] < keys[i] { return !ascending }
      return i < j
    }
    return order.map { rows[$0] }
  }

  /// One row as tab-separated plain words (Copy Row).
  public static func rowText(_ row: [String]) -> String {
    row.map { Markdown.plain($0).replacingOccurrences(of: "\t", with: " ") }.joined(separator: "\t")
  }
}
