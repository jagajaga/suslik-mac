import Foundation
import Testing

/// The Graphs section has one card (GraphCard) and one floating panel (GraphPanel): every list, legend, details and
/// control is drawn in them, and the Memory page's cards are GraphCard too. This fails when a Graphs or Memory view draws
/// its own rounded box or glass (restyling copies one at a time leaves some behind); Memory ▸ Contours' screens too.
/// feature: graphs, memory.page, contours.review
@Suite struct GraphsComponentGuardTests {
  static let shapes = [".glassEffect(", "RoundedRectangle(cornerRadius", ".background(.regularMaterial", ".background(.thinMaterial", "Capsule().fill("]
  static let owners = ["struct GraphCard<", "struct GraphPanel<", "struct GraphDot:", "struct GraphTag:"]

  @Test func oneCardOnePanel() throws {
    let files = try SelectionSummaryGuardTests.swiftFiles()
      .filter { ["Graph", "Memory", "Contour"].contains(where: $0.lastPathComponent.hasPrefix) }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
    #expect(files.count >= 5, "the Graphs views: \(files.map(\.0))")
    var own: [String] = []
    var definitions = 0
    for (name, lines) in files {
      for (i, l) in lines.enumerated() {
        if Self.owners.contains(where: l.contains) { definitions += 1; continue }
        if Self.shapes.contains(where: l.contains), !Self.inside(lines, i) {
          own.append("\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))")
        }
      }
    }
    #expect(definitions == Self.owners.count)
    #expect(own.isEmpty, "Use GraphCard or GraphPanel:\n\(own.joined(separator: "\n"))")
    // The pages are built from them.
    for (name, uses) in [("GraphsView.swift", ["GraphPanel", "GraphCard"]), ("GraphLists.swift", ["GraphCard"]),
                         ("MemoryView.swift", ["GraphCard"]), ("MemoryHealth.swift", ["GraphCard"])] {
      let lines = try #require(files.first { $0.0 == name }?.1)
      for u in uses {
        #expect(lines.contains { ($0.contains(u + "(") || $0.contains(u + " {")) && !$0.contains("struct ") }, "\(name) uses \(u)")
      }
    }
  }

  /// Whether line [i] is in the body of one of the shared components (from its line to the next top-level `}`).
  static func inside(_ lines: [String], _ i: Int) -> Bool {
    guard let start = lines[..<i].lastIndex(where: { l in owners.contains(where: l.contains) }) else { return false }
    return !lines[start..<i].contains { $0 == "}" }
  }
}
