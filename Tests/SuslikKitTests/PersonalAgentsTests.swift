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

  func testLinks() {
    XCTAssertNil(AgentResults.webLink("file:///etc/hosts"))
    XCTAssertNil(AgentResults.webLink("https://a@b.example"))
    XCTAssertNotNil(AgentResults.webLink("https://example.org"))
  }
}
