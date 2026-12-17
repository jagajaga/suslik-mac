import Foundation
import Testing

@testable import CirclesCore

// feature: approvers.recovery
// What an app checks before it signs or pins anything (frontdesk/PROTOCOL.md §15), against the server's own cases
// (Vectors/app/app-signing.json): the pins of a recovery blob, and a name or title from outside drawn on one line. The
// cases about what is signed are SuslikKitTests' CirclesAppSigningTests.

@Suite struct AppSigningTests {
  static let v = V.load("app/app-signing.json")

  /// A recovery blob is this server's only when its three pins and the key the code derives are those of the chain the
  /// server sent, at that moment: a forged genesis, a rotated or waiting code, a pin too few or too many is none.
  @Test func recoveryPinsFitOnlyTheirOwnChain() throws {
    let chains = try #require(Self.v["recovery"]?["chains"]?.object), cases = try #require(Self.v["recovery"]?["cases"]?.array)
    #expect(cases.count >= 20 && chains.count >= 8)
    for c in cases {
      let name = c["name"]!.string!, chain = chains[c["chain"]!.string!]!, now = c["now"]!.int!
      let graw = V.hex(chain["genesis_hex"]!.string!)
      var records: [String: [Data]] = [:]
      for r in chain["records_hex"]!.array! {
        let raw = V.hex(r.string!)
        records[try DCBOR.decode(raw)["chain"]!.string!, default: []].append(raw)
      }
      // recovery starts with no pin of its own: the chain is replayed from the genesis it was sent, then compared
      var st = try Chains.verify(genesis: graw, records: records, pinned: try Genesis.fingerprint(graw))
      Chains.settleRotations(&st, now: now)
      let pins = c["pins"]!.object!.compactMapValues(\.string)
      #expect(Recovery.pinsFit(pins, derived: c["derived_recovery_pub"]!.string!, state: st, now: now) == c["ok"]!.bool!, "\(name)")
    }
  }

  @Test func aNameFromOutsideIsDrawnOnOneLine() throws {
    let cases = try #require(Self.v["lines"]?["cases"]?.array)
    #expect(cases.count >= 14)
    for c in cases { #expect(OneLine.clean(c["in"]!.string!) ?? "" == c["out"]!.string!, "\(c["name"]!.string!)") }
    // a piece that is already such a line is drawn as it came; any other is not drawn at all
    for c in cases where !c["out"]!.string!.isEmpty {
      let same = c["in"]!.string! == c["out"]!.string!
      #expect((OneLine.exact(c["in"]!.string!) != nil) == same, "\(c["name"]!.string!)")
    }
  }
}
