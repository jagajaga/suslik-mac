import Foundation
import Testing
import SwiftUI
@testable import Suslik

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
      if ["QuickAsk.swift", "SearchPalette.swift", "LivePanel.swift", "RecorderBanner.swift"].contains(f.lastPathComponent) {
        #expect(lines.contains { $0.contains(".floatingCard()") }, "\(f.lastPathComponent) should use floatingCard()")
      }
    }
    #expect(own.isEmpty, "Use floatingCard() for a floating panel's card:\n\(own.joined(separator: "\n"))")
  }
  // feature: live.panel
  // The card includes the clear space its shadow needs: a panel that pads its card itself gave it
  // less room than its shadow takes, and the window cut the shadow into a grey frame around the card (the live panel,
  // 2026-12-04, "frame around").
  @Test func noPanelPadsItsCardItself() throws {
    var own: [String] = []
    for f in SelectionSummaryGuardTests.swiftFiles() {
      let lines = try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() where l.contains(".floatingCard()") {
        let next = lines[(i + 1)...].first { !$0.trimmingCharacters(in: .whitespaces).isEmpty }?.trimmingCharacters(in: .whitespaces) ?? ""
        if next.hasPrefix(".padding(") { own.append("\(f.lastPathComponent):\(i + 2)") }
      }
    }
    #expect(own.isEmpty, "floatingCard() keeps the clear space its shadow needs (FloatingCard.space); no padding of its own:\n\(own.joined(separator: "\n"))")
  }

  /// The space is at least the shadow's reach on every side (it falls `shadowY` points down).
  @Test func theSpaceHoldsTheShadow() {
    let s = FloatingCard.space, r = FloatingCard.shadowRadius, y = FloatingCard.shadowY
    #expect(s.leading >= r && s.trailing >= r && s.top >= r - y && s.bottom >= r + y)
  }

  /// feature: live.session
  /// Both apps show one answer card, SuslikUI's LiveAnswerCard, and it reads the answer without
  /// its "[mm:ss]" marks: through LiveCitations.plain, never the raw text (the iPhone showed "[00:04]", 2026-12-04).
  @Test func liveAnswersAreShownWithoutTheirMarks() throws {
    let root = SelectionSummaryGuardTests.sources.deletingLastPathComponent().deletingLastPathComponent()
    let card = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/LiveAnswerCard.swift"), encoding: .utf8)
    #expect(card.contains("Text(LiveCitations.plain(answer.text))"), "LiveAnswerCard: show the answer through LiveCitations.plain")
    for path in ["Sources/SuslikUI/LiveAnswerCard.swift", "Sources/Suslik/Live/LivePanel.swift", "iOS/App/LiveScreen.swift"] {
      let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      #expect(!text.contains("Text(answer.text)"), "\(path): the answer's raw text shows its [mm:ss] marks")
    }
    for path in ["Sources/Suslik/Live/LivePanel.swift", "iOS/App/LiveScreen.swift"] {
      let text = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
      #expect(text.contains("LiveAnswerCard(answer:"), "\(path): show answers with SuslikUI's LiveAnswerCard")
      #expect(!text.contains("AnswerCard: View"), "\(path): an answer card of its own (one card: SuslikUI's LiveAnswerCard)")
    }
  }

  /// feature: live.room
  /// The iPhone's answer cards share one divider inset, at the card's leading edge as the
  /// transcript's: List otherwise starts it under each card's first text (after an icon or a spinner), so the dividers
  /// between cards stepped in and out (2026-12-04).
  @Test func iPhoneAnswerDividersShareTheirInset() throws {
    let root = SelectionSummaryGuardTests.sources.deletingLastPathComponent().deletingLastPathComponent()
    let text = try String(contentsOf: root.appendingPathComponent("iOS/App/LiveScreen.swift"), encoding: .utf8)
    let card = try #require(text.range(of: "private func answerCard(").map { String(text[$0.lowerBound...]).components(separatedBy: "\n  }\n")[0] })
    #expect(card.contains("LiveAnswerCard(answer:"), "the iPhone's answer rows: SuslikUI's LiveAnswerCard")
    #expect(card.contains(".alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }"), "answerCard: pin the divider to the card's leading edge")
  }
}
