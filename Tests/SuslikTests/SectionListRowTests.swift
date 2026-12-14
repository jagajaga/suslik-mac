import Foundation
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
}
