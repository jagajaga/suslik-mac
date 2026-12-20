import XCTest
import SuslikKit

// feature: agents
final class PersonalAgentsTests: XCTestCase {
  func testSharedFixtures() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/agents/v1/fixtures")
    for name in ["cards-listings", "tracker-table-fares", "checklist-tasks"] {
      let data = try Data(contentsOf: dir.appendingPathComponent(name + ".json"))
      let bundle = try JSONDecoder().decode(AgentResults.self, from: data)
      XCTAssertFalse(bundle.items?.isEmpty ?? true)
      XCTAssertFalse(bundle.agent.layouts.isEmpty)
    }
  }

  func testDraftCannotOpenAnUnlistedChat() throws {
    let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    let data = try Data(contentsOf: dir.appendingPathComponent("Fixtures/agents/v1/fixtures/cards-listings.json"))
    let bundle = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var agent = try XCTUnwrap(bundle["agent"] as? [String: Any])
    func decode() throws -> PersonalAgent {
      try JSONDecoder().decode(PersonalAgent.self, from: JSONSerialization.data(withJSONObject: agent))
    }
    XCTAssertEqual(try decode().askChatID, 101)
    agent["state"] = "draft"
    XCTAssertNil(try decode().askChatID)
  }

  func testOnlyLookActionsWithStatusSendACommand() throws {
    func command(_ payload: String) throws -> [String: String]? {
      let json = #"{"id":"save","label":"Save","kind":"look","payload":\#(payload)}"#
      return try JSONDecoder().decode(PersonalAgent.Action.self, from: Data(json.utf8)).lookCommand(item: "result")
    }
    XCTAssertNil(try command(#"{"compare":true}"#))
    XCTAssertNil(try command(#"{"open":"url"}"#))
    for payload in [#"{"setStatus":"saved"}"#, #"{"open":"url","setStatus":"saved"}"#] {
      XCTAssertEqual(try command(payload), ["item": "result", "action": "save"])
    }
  }

  func testLinks() {
    XCTAssertNil(AgentResults.webLink("file:///etc/hosts"))
    XCTAssertNil(AgentResults.webLink("https://a@b.example"))
    XCTAssertNotNil(AgentResults.webLink("https://example.org"))
  }
}
