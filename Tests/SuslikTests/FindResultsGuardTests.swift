import Foundation
import Testing

/// The search's results look and behave the same wherever they are shown (the ⌘K palette, the middle column under the
/// toolbar's field, the iPhone's Search tab): one list (FindResultsList) with one row (ResultRow). This fails when a place builds its own row or
/// its own list. feature: search.universal
@Suite struct FindResultsGuardTests {
  static func sources() throws -> [(name: String, lines: [String])] {
    try SelectionSummaryGuardTests.swiftFiles().map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
  }

  @Test func oneResultRowAndOneList() throws {
    let files = try Self.sources()
    #expect(files.count > 20)
    let rowType = try Regex(#"(struct|class|enum)\s+\w*(Result|Hit|Found|Find)\w*Row\b"#)
    var own: [String] = []
    for (name, lines) in files {
      for (i, l) in lines.enumerated() {
        let at = "\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))"
        // A row type for results: only the one.
        if l.contains(rowType), !(name == "FindResults.swift" && l.contains("struct ResultRow: View")) { own.append(at) }
        // The row is made in one place: the shared list.
        if l.contains("ResultRow("), name != "FindResults.swift" { own.append(at) }
        // The list's own "search everything" row is gone: the column shows the results themselves.
        if l.contains("Search everything for") { own.append(at) }
      }
    }
    #expect(own.isEmpty, "Use FindResultsList and its ResultRow for search results:\n\(own.joined(separator: "\n"))")
    let palette = try #require(files.first { $0.name == "SearchPalette.swift" }?.lines)
    let column = try #require(files.first { $0.name == "SearchColumn.swift" }?.lines)
    let shared = try #require(files.first { $0.name == "FindResults.swift" }?.lines)
    #expect(shared.filter { $0.contains("struct ResultRow: View") }.count == 1)
    // The iPhone's Search tab shows the same list.
    let phone = SelectionSummaryGuardTests.sources.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("iOS/App/SearchScreen.swift")
    let search = try String(contentsOf: phone, encoding: .utf8).components(separatedBy: "\n")
    #expect(search.contains { $0.contains("FindResultsList(model:") }, "the iPhone's Search tab shows the shared list")
    #expect(!search.contains { $0.contains("ResultRow(") }, "the iPhone's Search tab makes no row of its own")
    #expect(palette.contains { $0.contains("FindResultsList(model:") }, "the palette shows the shared list")
    #expect(column.contains { $0.contains("FindResultsList(model:") }, "the column shows the shared list")
    // Both open a result the same way.
    #expect(column.contains { $0.contains("SearchPalette.open(") })
  }
}
