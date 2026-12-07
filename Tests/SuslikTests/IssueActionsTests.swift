import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// Memory's review screens (feature: memory.page): an answer that cannot be done is never a button, and a kind with
/// nothing to answer (groups the apps cannot name) is never a "Needs you" row ("Name It" greyed beside "Naming a group
/// is not in the apps yet", 5 Dec 2026).
@MainActor @Suite struct IssueActionsTests {
  @Test func anAnswerThatCannotBeDoneIsNoButton() async throws {
    let issues = try await DemoBackend(wordDelay: 0).graphIssues()
    #expect(!issues.items.filter { $0.kind == "unnamed_group" }.isEmpty)
    for issue in issues.items {
      let shown = MemoryHome.primary(issue) + MemoryHome.more(issue)
      #expect(shown.allSatisfy { $0.available }, "\(issue.id) draws a fix it cannot do as a button")
      #expect(!shown.contains { $0.kind == "name" })
    }
    #expect(!MemoryHome.reviewKinds.contains("unnamed_group"))
  }

  @Test func aWrongDateOffersItsThreeAnswersOnItsOwnRoute() async throws {
    let issues = try await DemoBackend(wordDelay: 0).graphIssues()
    let dates = issues.items.filter { $0.kind == "bad_date" }
    #expect(dates.count == 3)
    for d in dates {
      #expect(MemoryHome.primary(d).map(\.kind) == ["fix_date", "remove", "fine"])
      #expect(MemoryHome.primary(d).map(GraphText.action) == ["Fix Date…", "Remove…", "Keep as Is"])
      #expect(MemoryHome.more(d).map(\.kind) == ["ask"])
      for a in MemoryHome.primary(d) { #expect(GraphIssue.Action.factPath(a.path ?? "")) }
    }
    // Fix Date posts the day picked; nothing but the fact routes and the people routes is ever posted to.
    let fix = try PendingGraphFix(MemoryHome.primary(dates[1])[0], issue: dates[1].id, input: "2030-03-24")
    #expect(fix.body == ["date": "2030-03-24"])
    #expect(!GraphIssue.Action.allowed("/api/v1/graphs/facts/../../x/remove"))
    #expect(!GraphIssue.Action.allowed("/api/v1/graphs/facts/6a1f0c2e-7d3b/delete-all"))
  }
}
