import Foundation
import Testing

/// Several things selected in a list (chats, notifications, meetings) look the same in the detail column: one
/// SelectionSummary. This fails when a list builds its own (a "N Things Selected" headline or a stack of icons).
@Suite struct SelectionSummaryGuardTests {
  static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/Suslik")

  static func swiftFiles() -> [URL] {
    let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
    return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
  }

  @Test func everySelectionSummaryIsTheSharedOne() throws {
    let headline = try Regex(#"\\\([^)]*\) [A-Z][a-z]+ Selected""#)
    // A stack of big icons, each well behind the one before it (a row of small discs is something else).
    let stack = try Regex(#"HStack\(spacing: -([1-9]\d)"#)
    var own: [String] = []
    for f in Self.swiftFiles() where f.lastPathComponent != "SelectionSummary.swift" {
      let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() {
        let shared = l.contains("SelectionSummary(") || l.contains(".navigationTitle(")
        if (l.contains(headline) && !shared) || l.contains(stack) { own.append("\(f.lastPathComponent):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))") }
      }
    }
    #expect(Self.swiftFiles().count > 20)
    #expect(own.isEmpty, "Use SelectionSummary for a selection's detail column:\n\(own.joined(separator: "\n"))")
  }
}
