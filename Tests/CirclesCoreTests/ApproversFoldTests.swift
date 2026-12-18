import Foundation
import Testing

@testable import CirclesCore

/// The approvers chain as every reader replays it (frontdesk/vectors/approvers-fold.json): each step's record after the
/// genesis and every record accepted before it. The app's replay (Chains.verify, which has no clock) takes it exactly
/// when the vector's `on_replay` says so, and after an accepted step it holds the step's approvers, recovery key and
/// rotations as far as it models them.
@Suite struct ApproversFoldTests {
  static func replay() -> (wrongTake: [(Int, String)], wrongState: [(Int, String)], steps: Int) {
    let v = V.load("approvers-fold.json")
    let graw = V.hex(v["genesis_hex"]!.string!), pin = try! Genesis.fingerprint(graw)
    let names = v["names"]!.object!.compactMapValues(\.string)
    let published = v["published"]?.object?.compactMapValues(\.string) ?? [:]
    var accepted: [Data] = []
    var wrongTake: [(Int, String)] = [], wrongState: [(Int, String)] = []
    let steps = v["steps"]!.array!
    for (i, s) in steps.enumerated() {
      let rec = V.hex(s["record_hex"]!.string!)
      let at = "step \(i) \(s["op"]?.string ?? "") (\(s["verdict"]?.string ?? "")): \(s["what"]?.string ?? "")"
      let st = try? Chains.verify(genesis: graw, records: ["approvers": accepted + [rec]], pinned: pin, published: { published[$0] })
      let onReplay = s["on_replay"]?.bool ?? false
      if (st != nil) != onReplay { wrongTake.append((i, "\(at): replay \(st != nil ? "took" : "refused") it")) }
      guard s["verdict"]?.string == "accepted" else { continue }
      accepted.append(rec)
      guard var st else { continue }
      Chains.settleRotations(&st, now: s["now_ms"]!.int!)
      let want = s["state"]!
      for (name, a) in want["approvers"]!.object! {
        guard let key = names[name], let have = st.approvers[key] else { wrongState.append((i, "\(at): no approver \(name)")); continue }
        let revoked = a["revoked_at"]?.int.map(Int.init)
        if have.added != Int(a["added"]!.int!) || have.kind != a["kind"]!.string! || have.revokedAt != revoked {
          wrongState.append((i, "\(at): \(name) is added \(have.added) \(have.kind) revoked \(String(describing: have.revokedAt)), not \(a)"))
        }
      }
      if Set(st.approvers.keys) != Set(want["approvers"]!.object!.keys.compactMap { names[$0] }) {
        wrongState.append((i, "\(at): approvers \(st.approvers.keys.sorted())"))
      }
      if st.effectiveRecoveryPub(now: s["now_ms"]!.int!) != want["recovery_pub"]!.string! { wrongState.append((i, "\(at): the recovery key")) }
      let rotations = (want["pending_rotations"]?.array ?? []).map { r in
        "\(r["seq"]!.int!) cancelled \(r["cancelled"]?.isNull == false) settled \(r["settled"]!.bool!)"
      }
      let haveRotations = st.rotations.map { "\($0.seq) cancelled \($0.cancelled) settled \($0.settled)" }
      if haveRotations != rotations { wrongState.append((i, "\(at): rotations \(haveRotations), not \(rotations)")) }
    }
    return (wrongTake, wrongState, steps.count)
  }

  /// Where the app's replay stands: it has no approver_rule yet (the time rules: provisional and seasoned devices, a
  /// recovery revocation's 72-hour wait and the suspension meanwhile, ts_order), so it takes the first records those
  /// refuse (steps 10, 12, 14: a provisional device revoking; 16: ts_order) and from step 17 (a waited revocation it
  /// applies at once) holds another state. Everything before is every reader's, exactly; the rest is a known issue
  /// that turns this red once the rule is here.
  static let firstWrongTake = 10, firstWrongState = 17

  @Test func everyReaderReplaysTheApproversChainAlike() {
    let r = Self.replay()
    #expect(r.steps >= 100)
    let take = r.wrongTake.filter { $0.0 < Self.firstWrongTake }, state = r.wrongState.filter { $0.0 < Self.firstWrongState }
    #expect(take.isEmpty, "\(take.map(\.1).joined(separator: "\n"))")
    #expect(state.isEmpty, "\(state.map(\.1).joined(separator: "\n"))")
    #expect(r.wrongTake.filter { $0.0 < Self.firstWrongState }.map(\.0) == [10, 12, 14, 16], "the known gap, and no other before step 17")
    withKnownIssue("the app's replay has no approver_rule yet (suslik #140's time rules)") {
      #expect(r.wrongState.isEmpty && r.wrongTake.isEmpty, "\(r.wrongTake.count) takes and \(r.wrongState.count) states differ")
    }
  }
}
