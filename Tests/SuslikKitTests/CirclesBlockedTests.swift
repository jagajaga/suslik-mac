import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: circles.edit
// Blocked, as desk-core takes it (suslik#295, #296): only a policy.set2 carrying `blocked: true`, with nothing ticked,
// blocks; a circle that shares nothing and is not marked blocks no one; the old form never carries `blocked`. The Mac and
// the iPhone sign the marker only for Blocked, never sign an old-form circle that shares nothing (it would block), read a
// block back in either form, and keep it when they sign back what they read. Every name is invented.
@MainActor @Suite(.serialized) struct CirclesBlockedTests {
  static let policyOps: Set<String> = ["policy.set", "policy.set2"]

  /// The policy leaf of the last envelope sent to [path].
  static func policyLeaf(_ server: CirclesServer, _ path: String) throws -> Value {
    let s = try Envelope.Signed(wire: try #require(server.body(path)))
    return try #require(s.leaves.map(\.leaf).first { Self.policyOps.contains($0["op"]?.string ?? "") })
  }

  static func save(_ m: CirclesModel, _ id: String, _ p: CirclesLedger.Policy) async {
    await m.saveCircle(id, name: nil, urgent: nil, policy: p, members: nil)
  }

  /// Marked Blocked, Save signs a policy.set2 with the marker and nothing ticked, whatever the form still held; it reads
  /// back Blocked, signed back as it reads it stays Blocked, and only unticking Blocked ends it: then the circle shares
  /// nothing and blocks no one.
  @Test func blockedIsTheMarkerAndOnlyUntickingItEndsTheBlock() async throws {
    let server = CirclesServer(), m = await circlesModel(server), path = "api/v1/trust-circles/tc_WORKAAAA"
    await m.loadCircles()
    var p = try #require(m.ledger.policy("tc_WORKAAAA"))
    #expect(!p.blocked && !p.sharesNothing)
    p.blocked = true
    await Self.save(m, "tc_WORKAAAA", p)
    var leaf = try Self.policyLeaf(server, path)
    #expect(leaf["op"] == "policy.set2" && leaf["body"] == Ticks.nothingBody(circle: "tc_WORKAAAA", blocked: true), "\(leaf)")
    #expect(leaf["body"]?["blocked"] == true && leaf["body"]?["parts"] == [:] && m.notice?.bad != true)
    let back = try #require(m.ledger.policy("tc_WORKAAAA"))
    #expect(back.blocked && back.sharesNothing && back.intents.isEmpty)

    // signed back as it reads: still the marker
    await Self.save(m, "tc_WORKAAAA", back)
    leaf = try Self.policyLeaf(server, path)
    #expect(server.bodies(path).count == 2 && leaf["op"] == "policy.set2" && leaf["body"]?["blocked"] == true)
    #expect(m.ledger.policy("tc_WORKAAAA")?.blocked == true)

    // Blocked unticked, nothing else: shares nothing, no marker, blocks no one
    var off = back
    off.blocked = false
    await Self.save(m, "tc_WORKAAAA", off)
    leaf = try Self.policyLeaf(server, path)
    #expect(leaf["op"] == "policy.set2" && leaf["body"] == Ticks.nothingBody(circle: "tc_WORKAAAA", blocked: false), "\(leaf)")
    #expect(leaf["body"]?["blocked"] == nil)
    let end = try #require(m.ledger.policy("tc_WORKAAAA"))
    #expect(!end.blocked && end.sharesNothing)

    // and ticking something again is the old form, without the marker
    var some = end
    some.intents = ["availability": "free_busy_day"]
    await Self.save(m, "tc_WORKAAAA", some)
    leaf = try Self.policyLeaf(server, path)
    #expect(leaf["op"] == "policy.set" && leaf["body"]?["blocked"] == nil && m.ledger.policy("tc_WORKAAAA")?.blocked == false)
  }

  /// A new circle with nothing ticked shares nothing and blocks no one: a policy.set2 without the marker, never an
  /// old-form policy.set (which would block whoever is on it).
  @Test func aNewCircleWithNothingTickedBlocksNoOne() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    let id = try #require(await m.createCircle(name: "Book club", urgent: false, policy: CirclesLedger.Policy(), members: []))
    let leaf = try Self.policyLeaf(server, "api/v1/trust-circles")
    #expect(leaf["op"] == "policy.set2" && leaf["body"] == Ticks.nothingBody(circle: id, blocked: false), "\(leaf)")
    let p = try #require(m.ledger.policy(id))
    #expect(!p.blocked && p.sharesNothing)
    // one made Blocked from the start
    var b = CirclesLedger.Policy()
    b.blocked = true
    b.intents = ["availability": "segments"]
    let blocked = try #require(await m.createCircle(name: "Telemarketers", urgent: false, policy: b, members: []))
    #expect(try Self.policyLeaf(server, "api/v1/trust-circles")["body"] == Ticks.nothingBody(circle: blocked, blocked: true))
    #expect(m.ledger.policy(blocked)?.blocked == true)
  }

  /// A circle an older build signed in the old form with nothing on blocks (ticks.blocks): it reads back Blocked, and a
  /// Save of it as it reads signs the marker, so the block outlives the server's new rule.
  @Test func anOldFormCircleThatSharesNothingReadsBackBlocked() async throws {
    let server = CirclesServer(), m = await circlesModel(server)
    await m.loadCircles()
    // what an older build signed: the old form, nothing on (the gate refuses it now, so it is signed here by hand)
    let body: Value = ["circle": "tc_WORKAAAA", "contours": [], "intents": [:], "trip_lead_days": 3, "quotes_auto": false]
    let leaf = m.leaf("release", "policy.set", "policy:tc_WORKAAAA", body)
    let s = try m.device.signer(reason: "")
    let env = Envelope.make(op: "policy.set", key: s.keyID, ctr: m.device.nextCounter(floor: m.counterFloor), heads: m.ledger.heads, ts: m.now())
    _ = try await server.sectionsData("PUT", "api/v1/trust-circles/tc_WORKAAAA/policy", query: [],
                                      body: try await Envelope.sign(env: env, leaves: [leaf], signer: s).wire.jsonData)
    await m.loadCircles()
    let p = try #require(m.ledger.policy("tc_WORKAAAA"))
    #expect(p.blocked && p.sharesNothing)
    await Self.save(m, "tc_WORKAAAA", p)
    let signed = try Self.policyLeaf(server, "api/v1/trust-circles/tc_WORKAAAA")
    #expect(signed["op"] == "policy.set2" && signed["body"]?["blocked"] == true)
    #expect(m.ledger.policy("tc_WORKAAAA")?.blocked == true)
  }

  /// A policy.set2 signed elsewhere (another device, the proposals) reads back as what it releases, and Blocked only
  /// from its marker.
  @Test func aSet2ReadsBackAsItReleases() throws {
    var p = CirclesLedger.Policy(set2: ["circle": "tc_x", "kinds": ["availability": 2, "whereabouts": 1, "contact": "ask"], "parts": [:], "registry": .int(Ticks.version)],
                                 contours: [:])
    #expect(!p.blocked && p.intents == ["availability": "segments", "plans": "segments", "meeting_request": "segments", "whereabouts": "city"])
    p = CirclesLedger.Policy(set2: Ticks.nothingBody(circle: "tc_x", blocked: true), contours: [:])
    #expect(p.blocked && p.sharesNothing)
    // a marker desk-core would refuse, signed anyway: still a block, releasing nothing (fail closed)
    p = CirclesLedger.Policy(set2: ["circle": "tc_x", "kinds": ["availability": 2, "whereabouts": "ask", "contact": "ask"], "parts": [:],
                                    "registry": .int(Ticks.version), "blocked": false], contours: [:])
    #expect(p.blocked && p.sharesNothing)
  }

  /// The gate (`unshown`) holds it: no old-form record with `blocked` or with nothing on, and no policy.set2 but one
  /// that shares nothing as every reader reads it (the marker beside a tick is none). Nothing refused is sent.
  @Test func theGateSignsNoOtherBlock() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    await m.loadCircles()
    @MainActor func refused(_ op: String, _ body: Value) async {
      m.dismissNotice()
      await m.signedWrite(op: op, leaves: [m.leaf("release", op, "policy:tc_WORKAAAA", body)], method: "PUT",
                          path: "api/v1/trust-circles/tc_WORKAAAA/policy", target: "x", reason: "")
      #expect(m.notice?.text == m.word("grant.unshown") && m.notice?.bad == true, "\(op) \(body): \(m.notice?.text ?? "signed")")
    }
    let old: Value = ["circle": "tc_WORKAAAA", "contours": [], "intents": ["availability": "free_busy_day"], "trip_lead_days": 3, "quotes_auto": false]
    await refused("policy.set", old.setting("blocked", true))
    await refused("policy.set", old.setting("blocked", false))
    await refused("policy.set", old.setting("intents", [:]))
    await refused("policy.set", old.setting("intents", ["availability": "none"]))
    let marked = Ticks.nothingBody(circle: "tc_WORKAAAA", blocked: true)
    await refused("policy.set2", marked.setting("kinds", (marked["kinds"] ?? .null).setting("availability", 1)))
    await refused("policy.set2", marked.setting("blocked", false))
    await refused("policy.set2", Ticks.nothingBody(circle: "tc_WORKAAAA", blocked: false).setting("kinds", ["availability": 1, "whereabouts": "ask", "contact": "ask"]))
    await refused("policy.set2", marked.removing("registry"))
    #expect(server.writes.isEmpty)
    // the marker alone goes
    m.dismissNotice()
    await m.signedWrite(op: "policy.set2", leaves: [m.leaf("release", "policy.set2", "policy:tc_WORKAAAA", marked)], method: "PUT", path: "api/v1/trust-circles/tc_WORKAAAA/policy",
                        target: "x", reason: "")
    #expect(server.writes.count == 1 && m.notice?.bad != true)
  }

  /// The demo refuses what desk-core refuses (422 bad_policy, nothing appended): the marker beside a tick, a marker that
  /// is not true, a body of another shape, and an old-form policy.set with `blocked`; it takes the marker alone.
  @Test func theDemoRefusesABadPolicyAsTheServerDoes() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    await m.loadCircles()
    func code(_ op: String, _ body: Value) async throws -> String? {
      let s = try m.device.signer(reason: "")
      let env = Envelope.make(op: op, key: s.keyID, ctr: m.device.nextCounter(floor: m.counterFloor), heads: m.ledger.heads, ts: m.now())
      let wire = try await Envelope.sign(env: env, leaves: [m.leaf("release", op, "policy:tc_WORKAAAA", body)], signer: s).wire
      do { _ = try await server.sectionsData("PUT", "api/v1/trust-circles/tc_WORKAAAA/policy", query: [], body: wire.jsonData); return nil }
      catch let e as GatewayError { return e.body.flatMap { try? Value.parse(json: $0) }?["code"]?.string }
    }
    let marked = Ticks.nothingBody(circle: "tc_WORKAAAA", blocked: true)
    #expect(try await code("policy.set2", marked.setting("kinds", (marked["kinds"] ?? .null).setting("availability", 1))) == "bad_policy")
    #expect(try await code("policy.set2", marked.setting("blocked", false)) == "bad_policy")
    #expect(try await code("policy.set2", marked.setting("kinds", ["availability", "whereabouts", "contact"])) == "bad_policy")
    #expect(try await code("policy.set", ["circle": "tc_WORKAAAA", "contours": [], "intents": ["availability": "segments"], "trip_lead_days": 3,
                                          "quotes_auto": false, "blocked": true]) == "bad_policy")
    #expect(try await code("policy.set2", marked) == nil)
  }
}
