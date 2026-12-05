import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// Data health's issue rows (feature: graphs): a fix that cannot be done is never a greyed button. Its reason is a plain
/// sentence under the buttons ("Name It" greyed beside "Naming a group is not in the apps yet", 5 Dec 2026).
@MainActor @Suite struct IssueActionsTests {
  @Test func aFixThatCannotBeDoneIsNoButton() async throws {
    let issues = try await DemoBackend(wordDelay: 0).graphIssues()
    let groups = issues.items.filter { $0.kind == "unnamed_group" }
    #expect(!groups.isEmpty)
    for issue in issues.items {
      #expect(IssueRow.buttons(issue).allSatisfy { $0.available }, "\(issue.id) draws a fix it cannot do as a button")
    }
    for g in groups {
      #expect(!IssueRow.buttons(g).contains { $0.kind == "name" })
      #expect(IssueRow.buttons(g).map(\.kind) == ["ask"])
      #expect(IssueRow.notPossible(g) == "Only the web People page can name a group for now.")
    }
  }

  @Test func theReasonIsAWholeSentence() {
    func issue(_ whys: [String?]) -> GraphIssue {
      GraphIssue(id: "unnamed_group:tgchat_1", kind: "unnamed_group", severity: "medium", title: "A group has no name",
                 actions: whys.map { GraphIssue.Action(kind: "name", label: "Name it", available: false, why: $0) }
        + [GraphIssue.Action(kind: "ask", label: "Ask Suslik", prompt: "What is it?")])
    }
    #expect(IssueRow.notPossible(issue(["only the web People page can name a group for now"])) == "Only the web People page can name a group for now.")
    #expect(IssueRow.notPossible(issue(["Not yet."])) == "Not yet.")
    #expect(IssueRow.notPossible(issue([nil, "  "])) == nil)
    #expect(IssueRow.notPossible(issue([])) == nil)
    #expect(IssueRow.buttons(issue(["x"])).map(\.kind) == ["ask"])
  }
}
