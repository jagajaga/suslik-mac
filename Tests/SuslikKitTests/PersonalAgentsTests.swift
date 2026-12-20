import Foundation
import Testing
import SuslikKit

// feature: agents
@Suite struct PersonalAgentsTests {
  @Test func sharedFixtures() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/agents/v1/fixtures")
    for name in ["cards-listings", "tracker-table-fares", "checklist-tasks"] {
      let data = try Data(contentsOf: dir.appendingPathComponent(name + ".json"))
      let bundle = try JSONDecoder().decode(AgentResults.self, from: data)
      #expect(bundle.items?.isEmpty == false)
      #expect(!bundle.agent.layouts.isEmpty)
    }
  }

  @Test func draftCannotOpenAnUnlistedChat() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let data = try Data(contentsOf: dir.appendingPathComponent("Fixtures/agents/v1/fixtures/cards-listings.json"))
    let bundle = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var agent = try #require(bundle["agent"] as? [String: Any])
    func decode() throws -> PersonalAgent {
      try JSONDecoder().decode(PersonalAgent.self, from: JSONSerialization.data(withJSONObject: agent))
    }
    #expect(try decode().askChatID == 101)
    agent["state"] = "draft"
    #expect(try decode().askChatID == nil)
  }

  @Test func onlyLookActionsWithStatusSendACommand() throws {
    func command(_ payload: String) throws -> [String: String]? {
      let json = #"{"id":"save","label":"Save","kind":"look","payload":\#(payload)}"#
      return try JSONDecoder().decode(PersonalAgent.Action.self, from: Data(json.utf8)).lookCommand(item: "result")
    }
    #expect(try command(#"{"compare":true}"#) == nil)
    #expect(try command(#"{"open":"url"}"#) == nil)
    for payload in [#"{"setStatus":"saved"}"#, #"{"open":"url","setStatus":"saved"}"#] {
      #expect(try command(payload) == ["item": "result", "action": "save"])
    }
  }

  @Test func indexAndRevisionHistory() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures/agents/v1/fixtures/cards-listings.json")
    var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    var agent = try #require(raw["agent"] as? [String: Any])
    func decode() throws -> AgentResults {
      try JSONDecoder().decode(AgentResults.self, from: JSONSerialization.data(withJSONObject: raw))
    }
    #expect(try decode().branches.isEmpty)
    #expect(try !decode().isEarlier)
    for state in ["running", "paused", "stopped", "finished", "draft"] {
      agent["state"] = state
      raw["agent"] = agent
      #expect(try decode().agent.onIndex == ["running", "paused"].contains(state))
    }
    raw["currentId"] = "replacement"
    raw["revisions"] = [agent]
    raw["workers"] = [
      ["id": "child", "status": "running", "parentId": "root"],
      ["id": "root", "status": "running"],
      ["id": "nested", "status": "failed", "parentId": "child"],
      ["id": "orphan", "status": "done", "parentId": "removed"],
      ["id": "cycle", "status": "running", "parentId": "cycle"],
    ]
    let old = try decode()
    #expect(old.isEarlier)
    #expect(old.revisions?.first?.id == old.agent.id)
    #expect(old.branches.map(\.id) == ["root", "child", "nested", "orphan", "cycle"])
    #expect(old.branches.map(\.depth) == [0, 1, 2, 0, 0])
  }

  @Test func links() {
    #expect(AgentResults.webLink("file:///etc/hosts") == nil)
    #expect(AgentResults.webLink("https://a@b.example") == nil)
    #expect(AgentResults.webLink("https://example.org") != nil)
  }
}
