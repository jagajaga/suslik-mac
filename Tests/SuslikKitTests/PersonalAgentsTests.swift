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
      #expect(try decode().agent.canEditTask == ["draft", "running", "paused"].contains(state))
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

extension OfflineNetworkTests {
  @Suite struct PersonalAgentsNetworkTests {
    @Test func editPostsTheOriginalAndRevisedTask() async throws {
      let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Fixtures/agents/v1/fixtures/cards-listings.json")
      let response = try Data(contentsOf: fixture)
      let bundle = try JSONDecoder().decode(AgentResults.self, from: response)
      let original = String(repeating: "Check for updates.\n", count: 190)
      NetStub.reset(.serve { _ in (200, response, [:]) })
      let client = NetStub.client(timeouts: .standard)
      let result = try await client.editAgentTask(bundle.agent.id, goal: bundle.agent.goal, expectedGoal: original)
      #expect(result.agent.goal == bundle.agent.goal)
      let request = try #require(NetStub.requests.first)
      #expect(request.httpMethod == "POST")
      #expect(request.url?.path == "/app/api/v1/agents/\(bundle.agent.id)/edit")
      let data = try #require(request.httpBody)
      #expect(try JSONDecoder().decode([String: String].self, from: data) == ["goal": bundle.agent.goal, "expectedGoal": original])
      NetStub.reset(.serve { _ in (409, Data(#"{"error":"Task changed"}"#.utf8), [:]) })
      await #expect(throws: GatewayError.self) {
        try await client.editAgentTask(bundle.agent.id, goal: original, expectedGoal: bundle.agent.goal)
      }
      #expect(NetStub.requests.count == 1)
    }

    @Test func deletionNeedsAnAcknowledgement() async throws {
      let client = NetStub.client(timeouts: .standard)
      NetStub.reset(.serve { _ in (200, Data(#"{"ok":true}"#.utf8), [:]) })
      try await client.deleteAgent("watch")
      let request = try #require(NetStub.requests.first)
      #expect(request.httpMethod == "POST")
      #expect(request.url?.path == "/app/api/v1/agents/watch/delete")
      let data = try #require(request.httpBody)
      #expect(try JSONDecoder().decode([String: Bool].self, from: data) == ["confirm": true])
      NetStub.reset(.serve { _ in (200, Data(#"{"ok":false}"#.utf8), [:]) })
      await #expect(throws: GatewayError.self) { try await client.deleteAgent("watch") }
      NetStub.reset(.serve { _ in (404, Data(), [:]) })
      await #expect(throws: GatewayError.self) { try await client.deleteAgent("watch") }
      NetStub.reset(.serve { r in
        if r.httpMethod == "GET" { return (200, Data(#"{"agents":[]}"#.utf8), [:]) }
        return (404, Data(), [:])
      })
      try await client.deleteAgent("watch")
      #expect(NetStub.requests.map(\.httpMethod) == ["POST", "GET"])
      NetStub.reset()
      await #expect(throws: GatewayError.self) { try await client.deleteAgent("../") }
      #expect(NetStub.requests.isEmpty)
    }
  }
}

extension PersonalAgentsTests {
  @Test func onlyTypedValidCoordinatesBecomePins() throws {
    func value(_ json: String) throws -> AgentResults.Value {
      try JSONDecoder().decode(AgentResults.Value.self, from: Data(json.utf8))
    }
    for json in [
      #"{"type":"text","lat":1,"lon":2,"value":"No pin"}"#,
      #"{"lat":1,"lon":2}"#,
      #"{"type":"geo","lat":48}"#,
      #"{"type":"geo","lat":false,"lon":0}"#,
      #"{"type":"geo","lat":"12","lon":2}"#,
      #"{"type":"geo","lat":90.1,"lon":0}"#,
      #"{"type":"geo","lat":-90.1,"lon":0}"#,
      #"{"type":"geo","lat":0,"lon":180.1}"#,
      #"{"type":"geo","lat":0,"lon":-180.1}"#,
    ] {
      #expect(try value(json).location == nil)
    }
    let pole = try #require(value(#"{"type":"geo","lat":90,"lon":-180,"label":"   "}"#).location)
    #expect(pole.latitude == 90 && pole.longitude == -180)
    #expect(pole.label == "90.0, -180.0")
    let zero = try #require(value(#"{"type":"geo","lat":0,"lon":0}"#).location)
    #expect(zero.latitude == 0 && zero.longitude == 0)
    let item = try JSONDecoder().decode(AgentResults.Item.self, from: Data("""
      {"id":"trip","status":"new","actions":[],"history":[],"fields":{
        "b":{"type":"geo","lat":2,"lon":3,"label":"  Approximate area  "},
        "a":{"type":"geo","lat":1,"lon":-2,"label":"Departure"},
        "c":{"type":"geo","lat":1,"lon":-2,"label":"Departure"}
      }}
      """.utf8))
    #expect(item.locations.map(\.label) == ["Departure", "Approximate area"])
    #expect(item.locations.map(\.longitude) == [-2, 3])
  }
}
