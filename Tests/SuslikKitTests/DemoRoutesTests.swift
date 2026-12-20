import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: circles.edit
// The demo's table of signed writes (DemoRoutes) is desk-core's own (frontdesk/vectors/writes.json, generated from its
// handlers), and the demo refuses what that table and verify_envelope refuse.
@Suite struct DemoRoutesTests {
  static let table: Value = {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return (try? Value.parse(json: Data(contentsOf: root.appendingPathComponent("CirclesCoreTests/Vectors/writes.json")))) ?? .null
  }()
  /// Ops the demo takes before the vendored table has them: gone from here once it does.
  static let ahead: Set<String> = ["contour.name"]
  /// Between two Susliks: no screen of the apps has it yet, so the demo takes none of it.
  static func ofPeers(_ r: Value) -> Bool { r["path"]?.string?.hasPrefix("/api/v1/peers") == true }
  static func strings(_ v: Value?) -> Set<String> { Set((v?.array ?? []).compactMap(\.string)) }

  @Test func theDemosRoutesAreTheServers() throws {
    let routes = try #require(Self.table["routes"]?.array).filter { !Self.ofPeers($0) }
    #expect(routes.count > 20)
    for r in routes {
      let method = r["method"]?.string ?? "", path = String((r["path"]?.string ?? "").dropFirst())
      let named = path.split(separator: "/").map { $0.hasPrefix(":") ? "x1" : String($0) }.joined(separator: "/")
      let mine = try #require(DemoRoutes.route(method, named), "the demo has no \(method) \(path)")
      #expect(Self.strings(r["ops"]).isDisjoint(with: Self.ahead), "the table has it now: delete it from `ahead`")
      #expect(mine.ops.subtracting(Self.ahead) == Self.strings(r["ops"]), "\(method) \(path)")
      let envOps = mine.decision ? DemoRoutes.decide : mine.text.map { [$0] } ?? mine.ops
      #expect(envOps.subtracting(Self.ahead) == Self.strings(r["env_op"]), "\(method) \(path)")
      #expect(mine.once == Self.strings(r["once"]), "\(method) \(path)")
      // a policy.set2 every reader cannot read, or an old-form one with `blocked`, is refused there (422 bad_policy)
      #expect(mine.set2Readable == (r["set2_readable"]?.bool == true), "\(method) \(path)")
      // release-hold's change names the ask's person, not the path's ask
      if !path.hasSuffix("/release-hold") { #expect((mine.subject != nil) == (r["of_path"]?.bool == true), "\(method) \(path)") }
    }
  }

  @Test func everyChangeIsOnTheServersChainAndObject() throws {
    let ops = try #require(Self.table["ops"]?.object)
    let routed = (Self.table["routes"]?.array ?? []).filter { !Self.ofPeers($0) }.reduce(into: Set<String>()) { $0.formUnion(Self.strings($1["ops"])) }
    let body: Value = .object(Dictionary(uniqueKeysWithValues: ["key", "asker", "circle", "person", "intent", "lang", "scope", "trip", "ask", "calendar"].map { ($0, .text("<\($0)>")) }))
    for op in routed where op != "statement.mark" {
      let mine = try #require(DemoRoutes.object(op, body), "the demo has no \(op)")
      let obj = ops[op]?["obj"]?.string?.replacingOccurrences(of: "<intent or contour>", with: "<intent>")
      #expect(mine.chain == ops[op]?["chain"]?.string && mine.obj == obj, "\(op)")
    }
  }

  private func leaf(_ op: String, _ body: Value, at v: Int = 0, obj: String? = nil) -> Value {
    let o = DemoRoutes.object(op, body)
    return Envelope.changeLeaf(chain: o?.chain ?? "release", op: op, obj: obj ?? o?.obj ?? "", baseVersion: v, body: body)
  }

  /// desk-core's code for [leaves] sent to [path] under [op] (the first leaf's, unless given); nil: taken.
  private func code(_ method: String, _ path: String, _ leaves: [Value], op: String? = nil, content: Value? = nil, extra: [String: Value] = [:],
                    have: Int = 0, newest: String? = nil) async throws -> String? {
    let signer = SoftwareSigner()
    let env = Envelope.make(op: op ?? leaves[0]["op"]?.string ?? "", key: signer.keyID, ctr: 1, heads: Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, String(repeating: "0", count: 64)) }), ts: 0)
    var b = try await Envelope.sign(env: env, leaves: leaves, signer: signer).wire.object ?? [:]
    if let content { b["content"] = content }
    for (k, v) in extra { b[k] = v }
    return DemoRoutes.refusal(method, path, .object(b), version: { _, _ in have }, known: { _ in false },
                              heads: newest.map { (["approvers": $0], ["approvers": 1]) })?.body.flatMap { try? Value.parse(json: $0) }?["code"]?.string
  }

  @Test func theDemoRefusesWhatTheServerRefuses() async throws {
    let a: Value = ["circle": "tc_A", "people": []], b: Value = ["circle": "tc_B", "people": []]
    let members = leaf("circle.members", a)
    #expect(try await code("PUT", "api/v1/trust-circles/tc_A/members", [members]) == nil)
    #expect(try await code("PUT", "api/v1/trust-circles/tc_B/members", [members]) == "bad_leaf", "the path names another circle")
    #expect(try await code("PUT", "api/v1/trust-circles/tc_A/policy", [members]) == "op_not_here")
    #expect(try await code("POST", "api/v1/nowhere/at/all", [members]) == "not_found")
    #expect(try await code("POST", "api/v1/circles/changes", [members, leaf("circle.members", b)]) == nil, "a move")
    #expect(try await code("POST", "api/v1/circles/changes", [members], op: "circle.save") == "op_not_here", "an op of the app's own")
    #expect(try await code("POST", "api/v1/circles/changes", [members, leaf("stop.all", ["on": true])], op: "stop.all") == "bad_envelope", "not the first leaf's op")
    #expect(try await code("POST", "api/v1/circles/changes", [leaf("circle.members", a, obj: "members:tc_B")]) == "op_not_here", "its object is another one")
    #expect(try await code("POST", "api/v1/circles/changes", [members], extra: ["reason": "x"]) == "bad_envelope", "a field the server does not know")
    // versions: from the chain, then counting the envelope's own
    #expect(try await code("PUT", "api/v1/trust-circles/tc_A/members", [members], have: 1) == "stale")
    let pending = leaf("asker.pending", ["asker": "as_A", "cred_sha256": "x"], at: 3)
    for (v, want) in [(4, nil), (3, "stale"), (5, "stale")] as [(Int, String?)] {
      let nonce = leaf("asker.nonce", ["asker": "as_A", "cred_sha256": "x", "nonce": "n", "ts": 0], at: v)
      #expect(try await code("POST", "api/v1/askers/as_A/nonce", [pending, nonce], have: 3) == want)
    }
    let add = { (v: Int) in self.leaf("approver.add", ["key": "k"], at: v) }
    #expect(try await code("POST", "api/v1/approvers", [add(0), add(1)]) == "stale", "no second one on the approvers chain")
    let one = ContentRow("iPad"), name2 = leaf("approver.name", ["key": "k", "name_sha": .text(one.hash)])
    #expect(try await code("POST", "api/v1/approvers", [add(0), name2], content: .object([one.hash: one.row])) == nil, "a device and its name")
    #expect(try await code("POST", "api/v1/approvers", [name2], content: .object([one.hash: one.row])) == "bad_leaf", "a name alone adds no device")
    // a removal names the newest approvers record; another change need not
    let zero = String(repeating: "0", count: 64), later = String(repeating: "1", count: 64)
    for (newest, want) in [(zero, nil), (later, "heads")] as [(String, String?)] {
      #expect(try await code("DELETE", "api/v1/approvers/k", [leaf("approver.revoke", ["key": "k"])], newest: newest) == want)
      #expect(try await code("POST", "api/v1/approvers", [add(0)], newest: newest) == nil)
    }
    let confirm = leaf("asker.confirm", ["asker": "as_A", "cred_sha256": "x"]), again = leaf("asker.confirm", ["asker": "as_A", "cred_sha256": "x"], at: 1)
    #expect(try await code("POST", "api/v1/askers/as_A/confirm", [confirm, again]) == "bad_leaf", "one at a time")
    // a name needs its text, and that very text
    let row = ContentRow("Friends"), other = ContentRow("Family")
    let name = leaf("circle.name", ["circle": "tc_A", "name_sha": .text(row.hash)])
    #expect(try await code("PATCH", "api/v1/trust-circles/tc_A", [name], content: .object([row.hash: row.row])) == nil)
    #expect(try await code("PATCH", "api/v1/trust-circles/tc_A", [name]) == "bad_content")
    #expect(try await code("PATCH", "api/v1/trust-circles/tc_A", [name], content: .object([row.hash: other.row])) == "bad_content")
    // a text leaf only where a text is checked
    let text: Value = ["t": "text", "salt": .text(Bytes.salt()), "sha256": .text(String(repeating: "a", count: 64))]
    #expect(try await code("POST", "api/v1/asks/ak_A/check", [text], op: "draft.check", extra: ["text": "x", "lang": "en"]) == nil)
    #expect(try await code("POST", "api/v1/circles/changes", [text], op: "draft.check") == "bad_leaf")
  }

  /// The demo's own server, asked as the app asks it: what the table refuses is refused and changes nothing; the same
  /// envelope sent again (its answer was lost) is taken, and stands on the chain once.
  @Test func theDemoServerTakesAChangeOnce() async throws {
    let demo = DemoBackend(wordDelay: 0), signer = SoftwareSigner()
    func records() async throws -> Int {
      let v = try Value.parse(json: try await demo.sectionsData("GET", "api/v1/logs", query: [], body: nil))
      return (v["records"]?.object ?? [:]).values.reduce(0) { $0 + ($1.array?.count ?? 0) }
    }
    func wire(_ v: Int) async throws -> Data {
      let env = Envelope.make(op: "stop.all", key: signer.keyID, ctr: 1, heads: Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, String(repeating: "0", count: 64)) }), ts: 0)
      return try await Envelope.sign(env: env, leaves: [leaf("stop.all", ["on": true], at: v)], signer: signer).wire.jsonData
    }
    let before = try await records(), stop = try await wire(0), stale = try await wire(7)
    #expect(before > 0)
    await #expect(throws: GatewayError.self) { _ = try await demo.sectionsData("POST", "api/v1/circles/changes", query: [], body: stale) }
    #expect(try await records() == before, "a refused change is nowhere")
    _ = try await demo.sectionsData("POST", "api/v1/circles/changes", query: [], body: stop)
    #expect(try await records() == before + 1)
    _ = try await demo.sectionsData("POST", "api/v1/circles/changes", query: [], body: stop)
    #expect(try await records() == before + 1, "the same one again")
  }
}
