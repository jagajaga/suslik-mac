import Foundation
import Testing

@testable import CirclesCore

// feature: circles.edit
/// The circles registry and frontdesk/ticks.py's rules the app signs and reads circles' policies by, on the server's own
/// cases (Vectors/ticks.json): which record blocks, which policy.set2 body desk-core takes, the bodies a choice signs, the
/// choices that sign none, and what a record releases.
@Suite struct TicksTests {
  static let v = V.load("ticks.json")
  /// The contours the `blocks` cases were made with: one part of each kind (ticks.vectors' `every`).
  static var every: [String: Value] { v["blocked_refusals"]?.array?.first?["contours"]?.object ?? [:] }

  /// The registry inside the app is the vendored one, whole (scripts/sync-circles-vectors.sh writes it).
  @Test func theRegistryIsTheVendoredOne() throws {
    #expect(try Value.parse(json: TicksTableData.json) == Self.v["table"])
    #expect(Ticks.version == Self.v["table"]?["version"]?.int && Ticks.version > 0)
    #expect(Ticks.kinds("kind").count >= 3 && !Ticks.kinds("part").isEmpty)
    #expect(Ticks.registryWord("circle.blocked", lang: "en") == "Blocked" && Ticks.registryWord("circle.blocked", lang: "xx") == "Blocked")
  }

  /// Which policy record makes its list a block: a policy.set2 by its signed marker alone (any value, fail closed; never
  /// one without it, even sharing nothing), an old-form policy.set that shares nothing or carries `blocked`; and which
  /// policy.set2 bodies desk-core takes.
  @Test func whichRecordBlocksAndWhichBodyIsReadable() throws {
    let cases = try #require(Self.v["blocks"]?.array)
    #expect(cases.count >= 20 && cases.contains { $0["blocks"] == true } && cases.contains { $0["blocks"] == false })
    #expect(cases.contains { $0["readable"] == false && $0["blocks"] == true }, "a marker desk-core refuses still blocks")
    for c in cases {
      let op = try #require(c["op"]?.string), body = try #require(c["body"]), why = c["why"]?.string ?? ""
      #expect(Ticks.blocks(op: op, body: body) == c["blocks"]?.bool, "\(why)")
      if op == "policy.set2" { #expect(Ticks.readable(body, contours: Self.every) == c["readable"]?.bool, "\(why)") }
    }
  }

  /// The marker beside anything ticked, or not true, signs no policy.set2.
  @Test func theMarkerBesideATickSignsNoBody() throws {
    let cases = try #require(Self.v["blocked_refusals"]?.array)
    #expect(cases.count >= 3)
    for c in cases {
      #expect(throws: Ticks.Refused.self, "\(c["why"]?.string ?? "")") {
        try Ticks.set2Body(circle: "tc_x", choice: c["choice"]!, contours: c["contours"]?.object ?? [:])
      }
    }
  }

  /// A choice signs the server's policy.set2 body, byte for byte, and every reader derives the same from it: a block
  /// only from the ready-made Blocked circle, whose body carries the marker; no other body has a `blocked` key.
  @Test func choicesSignTheServersBodies() throws {
    let set2 = try #require(Self.v["set2"]?.array)
    #expect(set2.count >= 3)
    for c in set2 {
      let contours = c["contours"]?.object ?? [:], body = try #require(c["body"])
      if let choice = c["choice"], !choice.isNull { #expect(try Ticks.set2Body(circle: "tc_x", choice: choice, contours: contours) == body) }
      // a body built by hand that is not of its shape releases nothing, and desk-core takes none
      let derived = c["derived"]?["intents"]?.object ?? [:]
      #expect(Ticks.readable(body, contours: contours) == !derived.isEmpty, "\(c["why"]!)")
      let d = Ticks.derive(body, contours: contours)
      #expect(d.intents == c["derived"]?["intents"]?.object?.compactMapValues(\.string) && d.contours == c["derived"]?["contours"]?.array?.compactMap(\.string))
    }
    var marked = 0
    for t in try #require(Self.v["templates"]?.array) {
      let contours = Dictionary(uniqueKeysWithValues: (t["parts_by_kind"]?.object ?? [:]).flatMap { k, ps in (ps.array ?? []).compactMap(\.string).map { ($0, Value.object(["kind": .text(k)])) } })
      for ch in t["choices"]?.array ?? [] {
        let body = try Ticks.set2Body(circle: "tc_x", choice: ch["choice"] ?? .null, contours: contours)
        let blocked = t["circle"]?.string == Self.v["table"]?["blocked"]?["id"]?.string
        #expect(Ticks.blocks(op: "policy.set2", body: body) == blocked && (body["blocked"] != nil) == blocked, "\(t["circle"]!)")
        #expect(Ticks.readable(body, contours: contours))
        if blocked { marked += 1; #expect(body == Ticks.nothingBody(circle: "tc_x", blocked: true)) }
      }
    }
    #expect(marked >= 1)
  }

  /// A circle's records read back Blocked (ticks_of's `blocked`) from a policy.set2 with the marker and from an old-form
  /// policy.set that blocks, whichever form; one that only shares nothing does not.
  @Test func aBlockReadsBackInEitherForm() throws {
    let cases = try #require(Self.v["readback"]?.array)
    var seen = Set<String>()
    for c in cases {
      guard let p = c["policy"], !p.isNull else { continue }
      let blocked = c["ticks"]?["blocked"]?.bool == true
      if p["form"] == 2, let signed = p["set2"] {
        seen.insert("set2 \(blocked)")
        #expect(Ticks.blocks(op: "policy.set2", body: signed) == blocked, "\(c["why"]!)")
      } else {
        seen.insert("set \(blocked)")
        #expect(Ticks.blocks(op: "policy.set", body: p) == blocked, "\(c["why"]!)")
      }
    }
    #expect(seen == ["set2 true", "set2 false", "set true", "set false"])
  }

  /// The bodies the app signs for a circle that shares nothing: marked, the one blocked policy.set2 the rules allow; not
  /// marked, no `blocked` key at all.
  @Test func aCircleThatSharesNothingSignsTheMarkerOnlyWhenBlocked() {
    let marked = Ticks.nothingBody(circle: "tc_x", blocked: true), plain = Ticks.nothingBody(circle: "tc_x", blocked: false)
    let kinds = Value.object(Dictionary(uniqueKeysWithValues: Ticks.kinds("kind").map { ($0, Value.text("ask")) }))
    #expect(marked == ["circle": "tc_x", "kinds": kinds, "parts": [:], "registry": .int(Ticks.version), "blocked": true])
    #expect(plain == ["circle": "tc_x", "kinds": kinds, "parts": [:], "registry": .int(Ticks.version)])
    #expect(Ticks.blocks(op: "policy.set2", body: marked) && !Ticks.blocks(op: "policy.set2", body: plain))
    #expect(Ticks.readable(marked, contours: [:]) && Ticks.readable(plain, contours: [:]))
    #expect(Ticks.sharesNothing(op: "policy.set2", body: marked) && Ticks.sharesNothing(op: "policy.set2", body: plain))
  }
}
