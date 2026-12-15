import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik

/// A section list row's line ("6 waiting for you · 2 need your own answer · 1 to review") wraps only after a "·": a
/// count stays on the line of its label and no line starts with a "·" (the Russian Asks row read "Нужен ваш ответ:" /
/// "2 · Проверить: 1" at 1180, 14 Dec 2026).
@Suite struct SectionListRowTests {
  @Test func aRowLineWrapsOnlyBetweenItsParts() {
    let line = SectionListRow.wrapsBetweenParts("6 вопросов ждут вас · Нужен ваш ответ: 2 · Проверить: 1")
    // the only ordinary spaces left are the ones after each "·": the places a line may break
    #expect(line.components(separatedBy: " ").count == 3, "\(line)")
    #expect(line.components(separatedBy: "\u{00A0}· ").map { $0.replacingOccurrences(of: "\u{00A0}", with: " ") }
      == ["6 вопросов ждут вас", "Нужен ваш ответ: 2", "Проверить: 1"])
    // a sentence of one part keeps its spaces, so it still wraps between its words
    #expect(SectionListRow.wrapsBetweenParts("Группы людей и то, о чём каждая может спрашивать.") == "Группы людей и то, о чём каждая может спрашивать.")
  }

  /// As drawn: the row's line is as tall as the same line with no limit, at the list column's widths and down to one part a
  /// line (120), so no part of it ends in an ellipsis.
  @MainActor @Test(arguments: [120.0, 160.0, 220.0, 300.0]) func aRowLineIsNeverCut(width: Double) {
    let line = "6 вопросов ждут вас · Нужен ваш ответ: 2 · Проверить: 1 · Задержано: 2"
    func height(_ v: some View) -> CGFloat {
      let host = NSHostingView(rootView: v.frame(width: width, alignment: .leading))
      host.layoutSubtreeIfNeeded()
      return host.fittingSize.height
    }
    let drawn = height(SectionListRow.summaryText(line))
    let whole = height(Text(SectionListRow.wrapsBetweenParts(line)).font(.caption).fixedSize(horizontal: false, vertical: true))
    #expect(drawn == whole, "at \(width): \(drawn) drawn of \(whole)")
    #expect(whole > height(Text("Задержано: 2").font(.caption)) * 1.5, "at \(width) the line should take more than one line")
  }
}
