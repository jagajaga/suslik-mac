import Foundation
import Testing

@testable import CirclesCore

/// The approvers chain as every reader replays it (frontdesk/vectors/approvers-fold.json), all of it: each step's record
/// after the genesis and every record accepted before it, on its own chain. The app's replay (Chains.verify, which has no
/// clock) takes it exactly when the vector's `on_replay` says so; the rule with the writer's clock gives the writer's
/// verdict; and after each step the settled state is the vector's, field by field.
@Suite struct ApproversFoldTests {
  static let vector = V.load("approvers-fold.json")
  static let names = vector["names"]!.object!.compactMapValues(\.string)
  static let nameOf = Dictionary(uniqueKeysWithValues: names.map { ($1, $0) })

  static func verify(_ files: [String: [Data]]) throws -> Chains.State {
    let published = vector["published"]!.object!.compactMapValues(\.string)
    let genesis = V.hex(vector["genesis_hex"]!.string!)
    return try Chains.verify(genesis: genesis, records: files, pinned: Genesis.fingerprint(genesis), published: { published[$0] })
  }

  /// What a writer with the clock [now] answers (frontdesk/release_vectors.py writer_verdict, then its append): [st] is
  /// the chains before the record, settled at [now]; [taken] whether the replay takes it.
  static func verdict(_ st: Chains.State, _ raw: Data, now: Int64, taken: Bool) -> String {
    guard let r = try? DCBOR.decode(raw), let env = r["env"], let leaf = r["leaf"] else { return "malformed" }
    let key = env["key"]!.string!, op = leaf["op"]!.string!, body = leaf["body"]!, chain = leaf["chain"]!.string!
    let at = st.positions["approvers"]![env["heads"]!["approvers"]!.string!]!
    guard st.keyValid(key, narrowing: true), st.keyValid(key, at: at, narrowing: true) else { return "not_approver" }
    if !Chains.narrows(chain: chain, op: op, body: body), st.suspended(key) || st.suspended(key, at: at) { return "suspended" }
    if chain == "approvers" {
      do { _ = try Chains.approverRule(st, key: key, op: op, body: body, ts: env["ts"]!.int!, now: now) } catch { return error.code }
    }
    return taken ? "accepted" : "refused"
  }

  /// The state as the vector writes it.
  static func view(_ st: Chains.State, now: Int64) -> Value {
    func int(_ n: Int?) -> Value { n.map { .int(Int64($0)) } ?? .null }
    var approvers: [String: Value] = [:]
    for (key, a) in st.approvers {
      let state = a.revokedAt != nil ? "revoked" : st.suspended(key) ? "suspended" : a.provisionalUntil > now ? "provisional" : "valid"
      approvers[nameOf[key] ?? key] = [
        "kind": .text(a.kind), "state": .text(state), "added": int(a.added), "added_ms": .int(a.addedMs), "revoked_at": int(a.revokedAt),
        "provisional_until": .int(a.provisionalUntil), "last_revoke_ms": a.lastRevokeMs.map(Value.int) ?? .null,
        "key_valid": ["decision": .bool(st.keyValid(key)), "narrowing": .bool(st.keyValid(key, narrowing: true))],
      ]
    }
    return [
      "approvers": .object(approvers), "recovery_pub": .text(st.effectiveRecoveryPub(now: now)),
      "pending_revocations": .array(st.revocations.map { r in
        ["seq": int(r.seq), "target": .text(nameOf[r.target]!), "by": .text(nameOf[r.by]!), "effective_ms": .int(r.effectiveMs),
         "cancelled": int(r.cancelledAt), "settled": .bool(r.settled)]
      }),
      "pending_rotations": .array(st.rotations.map { r in
        ["seq": int(r.seq), "old": .text(nameOf[r.old]!), "new": .text(nameOf[r.newKey]!), "effective_ms": .int(r.effectiveMs),
         "cancelled": int(r.cancelledAt), "settled": .bool(r.settled)]
      }),
      "audit_sha256": .text(DeviceKeys.sha(st.auditPub(now: now)) ?? ""),
      "wraps": .object(Dictionary(uniqueKeysWithValues: ["approver.revoke", "recovery.rotate"].map { op in
        (op, .array(st.wrapDevices(op: op, body: ["key": .null], signer: recoveryKey(st), now: now).map { nameOf[$0] ?? $0 }.sorted().map { .text($0) }))
      })),
      "revocation_recovery_pub": st.wrapRecovery(op: "approver.revoke", body: [:], now: now).first.map { .text($0) } ?? .null,
    ]
  }

  /// The recovery approver in force.
  static func recoveryKey(_ st: Chains.State) -> String {
    st.approvers.values.filter { $0.kind == "recovery" && $0.revokedAt == nil }.map(\.key).first ?? ""
  }

  @Test func everyReaderReplaysTheApproversChainAlike() throws {
    let steps = Self.vector["steps"]!.array!
    #expect(steps.count >= 137)
    var files: [String: [Data]] = [:]
    var wrong: [String] = []
    for (i, s) in steps.enumerated() {
      let raw = V.hex(s["record_hex"]!.string!), chain = s["chain"]!.string!, now = s["now_ms"]!.int!
      let at = "step \(i) \(s["op"]!.string!) (\(s["verdict"]!.string!)): \(s["what"]!.string!)"
      var before = try Self.verify(files)
      Chains.settleRotations(&before, now: now)
      let with = files.merging([chain: (files[chain] ?? []) + [raw]]) { $1 }
      let after = try? Self.verify(with)
      if (after != nil) != s["on_replay"]!.bool! { wrong.append("\(at): the replay \(after != nil ? "took" : "refused") it") }
      let verdict = Self.verdict(before, raw, now: now, taken: after != nil)
      if verdict != s["verdict"]!.string! { wrong.append("\(at): the writer's verdict is \(verdict)") }
      if verdict == "ts_order", s["refusal_times"]?["last_ts"]?.int != before.approversTs { wrong.append("\(at): the newest approvers time") }
      if s["verdict"]!.string! == "accepted", after != nil { files = with }
      var st = try Self.verify(files)
      Chains.settleRotations(&st, now: now)
      let have = Self.view(st, now: now), want = s["state"]!
      for k in ["approvers", "pending_revocations", "pending_rotations", "recovery_pub", "audit_sha256", "wraps", "revocation_recovery_pub"] where have[k] != want[k] {
        let differ = k == "approvers" ? Set(have[k]!.object!.keys).union(want[k]!.object!.keys).filter { have[k]![$0] != want[k]![$0] }.sorted() : []
        wrong.append("\(at): \(k) \(differ.map { "\($0) \(have[k]![$0]?.json ?? "missing") not \(want[k]![$0]?.json ?? "missing")" }.joined(separator: "; "))")
      }
      if Set(want.object!.keys) != Set(have.object!.keys) { wrong.append("\(at): the vector's state has other fields") }
    }
    #expect(wrong.isEmpty, "\(wrong.count):\n\(wrong.prefix(30).joined(separator: "\n"))")
  }
}
