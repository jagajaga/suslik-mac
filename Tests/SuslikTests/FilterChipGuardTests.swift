import Foundation
import Testing

/// Filter chips look the same everywhere (the search's chips, Files' chips): one view, RemovableChip. This fails when
/// a place draws its own removable chip (a capsule with an × that takes a filter away). feature: files.sort_search
@Suite struct FilterChipGuardTests {
  @Test func oneRemovableChip() throws {
    let files = try SelectionSummaryGuardTests.swiftFiles().map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
    #expect(files.count > 20)
    var own: [String] = []
    var definitions = 0
    for (name, lines) in files {
      for (i, l) in lines.enumerated() {
        let at = "\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))"
        if l.contains("struct RemovableChip: View") { definitions += 1; continue }
        // The chip's own parts: its capsule and its "Remove this filter" ×.
        if l.contains("Capsule().fill(Color.accentColor.opacity(0.14))") || l.contains("\"Remove this filter\"") {
          if !(name == "SearchPalette.swift" && Self.insideRemovableChip(lines, i)) { own.append(at) }
        }
      }
    }
    #expect(definitions == 1)
    #expect(own.isEmpty, "Use RemovableChip for a removable filter chip:\n\(own.joined(separator: "\n"))")
    // Both places with filter chips use it.
    for name in ["SearchPalette.swift", "FilesView.swift"] {
      let lines = try #require(files.first { $0.0 == name }?.1)
      #expect(lines.contains { $0.contains("RemovableChip(icon:") }, "\(name) shows its chips with RemovableChip")
    }
  }

  /// Whether line [i] is in the body of `struct RemovableChip` (between its line and the next top-level `}`).
  static func insideRemovableChip(_ lines: [String], _ i: Int) -> Bool {
    guard let start = lines[..<i].lastIndex(where: { $0.contains("struct RemovableChip: View") }) else { return false }
    return !lines[start..<i].contains { $0 == "}" }
  }
}
