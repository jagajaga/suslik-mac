import Foundation
import Testing

/// Several things selected in a list (chats, notifications, meetings) look the same in the detail column: one
/// SelectionSummary. This fails when a list builds its own (a "N Things Selected" headline or a stack of icons).
@Suite struct SelectionSummaryGuardTests {
  static let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Sources/Suslik")

  /// The app's screens: the Mac app's own and the ones it shares with the iPhone app (SuslikUI).
  static let shared = sources.deletingLastPathComponent().appendingPathComponent("SuslikUI")

  static func swiftFiles() -> [URL] {
    [sources, shared].flatMap { dir -> [URL] in
      let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)
      return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }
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

/// The floating panels (Ask Суслик, the ⌘K search, the live assistant) are one card: `floatingCard()`. This fails when one builds its own
/// glass card. feature: search.universal
@Suite struct FloatingCardGuardTests {
  @Test func everyFloatingPanelUsesTheSharedCard() throws {
    var own: [String] = []
    for f in SelectionSummaryGuardTests.swiftFiles() {
      let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() where l.contains(".glassEffect(.regular, in: .rect(cornerRadius: 26))") || l.contains("glassEffect(.regular, in: .rect(cornerRadius: 26))") {
        if !(f.lastPathComponent == "QuickAsk.swift" && lines[max(0, i - 2)...i].contains { $0.contains("func floatingCard") }) { own.append("\(f.lastPathComponent):\(i + 1)") }
      }
      if ["QuickAsk.swift", "SearchPalette.swift", "LivePanel.swift"].contains(f.lastPathComponent) {
        #expect(lines.contains { $0.contains(".floatingCard()") }, "\(f.lastPathComponent) should use floatingCard()")
      }
    }
    #expect(own.isEmpty, "Use floatingCard() for a floating panel's card:\n\(own.joined(separator: "\n"))")
  }
}
