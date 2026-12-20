import Foundation

/// The approvers chain's rules for one change (a port of jagajaga/suslik `frontdesk/chains.py`: narrows, approver_rule,
/// _judge; docs/CIRCLES.md §8.2, PROTOCOL.md §4). Every reader applies them on replay; frontdesk/vectors/approvers-fold.json
/// pins each one.
extension Chains {
  /// How long a device added through recovery is provisional, and a recovery-key revocation of a seasoned device waits.
  public static let approverWaitMs: Int64 = 72 * 3600 * 1000
  /// A writer refuses a change signed longer before its clock than this, or later than `approverAheadMs` after it.
  static let approverSkewMs: Int64 = 30 * 1000
  static let approverAheadMs: Int64 = 2 * 1000
  /// An approvers record may be signed this much before the newest one.
  static let approverBackMs: Int64 = 5 * 1000
  /// The changes `approverRule` judges on replay (a component.add stands on its signer and its shape alone).
  static let ruledOps: Set<String> = ["approver.add", "approver.revoke", "recovery.rotate", "recovery.cancel"]
  /// What a suspended device may still sign.
  public static let suspendedMay: Set<String> = ["stop.all", "asker.revoke", "asker.suspend"]

  /// A change a suspended device may still sign: stop.all, asker.revoke, or an asker.suspend that suspends (`on` is
  /// exactly true; `on: false` lifts one, a widening). Never an approvers change.
  static func narrows(chain: String, op: String, body: Value) -> Bool {
    guard chain != "approvers", suspendedMay.contains(op) else { return false }
    return op != "asker.suspend" || body["on"]?.bool == true
  }

  /// Why the rule refuses a change; `code` is the reason desk-core answers with.
  struct Refused: Error, Equatable {
    let code: String
    let description: String
    init(_ code: String, _ description: String) { self.code = code; self.description = description }
  }

  enum Pending: Equatable { case rotation, revocation }

  /// The waiting removal of the device [target] that [key] may cancel at [now] (`recovery.cancel`): the seq that names it.
  /// nil when none waits, or the rule would refuse this key.
  public static func cancellableRemoval(_ st: State, of target: String, by key: String, now: Int64) -> Int? {
    guard let r = st.revocations.first(where: { $0.target == target && !$0.cancelled }),
      (try? approverRule(st, key: key, op: "recovery.cancel", body: ["seq": .int(Int64(r.seq))], ts: now)) != nil
    else { return nil }
    return r.seq
  }

  /// What a change does: at once or after a wait, whether a device it adds is provisional, what it cancels.
  struct Outcome {
    var atOnce = true
    var effectiveMs: Int64?
    var provisionalUntil: Int64 = 0
    var cancels: Pending?

    /// The same thing done, apart from the times it records.
    func does(_ o: Outcome) -> Bool { atOnce == o.atOnce && (provisionalUntil != 0) == (o.provisionalUntil != 0) && cancels == o.cancels }
  }

  /// The rules for one change signed by [key] at [ts]. Every time rule reads the change's time as `st.approversAt(ts)`,
  /// the newest the chain has seen. A replay has no clock and judges at that time only. With a clock ([now], a writer's)
  /// every time rule is judged twice, at the change's time and at the clock, and another outcome is refused with
  /// `clock`: a change signed just before a due time or a 72-hour edge is never taken as if the edge had not passed.
  static func approverRule(_ st: State, key: String, op: String, body: Value, ts: Int64, now: Int64? = nil) throws(Refused) -> Outcome {
    if let now, ts > now + approverAheadMs { throw Refused("clock", "signed after the server's clock") }
    if let now, ts < now - approverSkewMs { throw Refused("clock", "signed more than 30 seconds before the server's clock") }
    if let last = st.approversTs, ts < last - approverBackMs { throw Refused("ts_order", "signed before the last approvers change") }
    let at = st.approversAt(ts)
    func judged(_ t: Int64) -> Result<Outcome, Refused> {
      do throws(Refused) { return .success(try judge(st, key: key, op: op, body: body, at: t, signed: at)) } catch { return .failure(error) }
    }
    let mine = judged(at)
    if let now {
      let same = switch (mine, judged(st.approversAt(now))) {
      case (.success(let a), .success(let b)): a.does(b)
      case (.failure(let a), .failure(let b)): a.code == b.code
      default: false
      }
      if !same { throw Refused("clock", "the server's clock gives this change another outcome than the time it was signed") }
    }
    return try mine.get()
  }

  /// The rules judged at the time [t]; the times the change records (a wait's due time, a provisional device's end)
  /// count from [signed], its own time.
  private static func judge(_ st: State, key: String, op: String, body: Value, at t: Int64, signed: Int64) throws(Refused) -> Outcome {
    /// Revoked, or gone by [t] through a rotation or a recovery-key revocation that had taken effect.
    func removed(_ a: Approver) -> Bool { a.revokedAt != nil || st.removed(a.key, by: t) }
    /// A hardware approver enrolled more than 72 hours before [t].
    func seasoned(_ a: Approver) -> Bool { a.kind == "hardware" && t - a.addedMs > approverWaitMs }
    guard let s = st.approvers[key], !removed(s) else { throw Refused("not_approver", "the signer is not an approver") }
    if st.suspended(key) { throw Refused("suspended", "a device whose revocation is pending signs no approvers change") }
    var out = Outcome()
    switch op {
    case "approver.add":
      if s.kind == "recovery" {
        out.provisionalUntil = signed + approverWaitMs
      } else if s.provisionalUntil > t {
        out.provisionalUntil = s.provisionalUntil  // a provisional device's device stays provisional
      }
    case "approver.revoke":
      guard let x = body["key"]?.string.flatMap({ st.approvers[$0] }), !removed(x) else { throw Refused("unknown_key", "revokes an unknown key") }
      if x.kind == "recovery" { throw Refused("recovery_approver", "the recovery approver is replaced only by recovery.rotate") }
      // whatever is pending: else the recovery key revokes a device (it waits), adds its own, and that one revokes the
      // device at once
      if s.provisionalUntil > t, x.added < s.added {
        throw Refused("provisional", "a device added through recovery revokes no older approver for 72 hours")
      }
      if st.revocations.contains(where: { $0.target == x.key && !$0.cancelled }) {
        if s.kind == "recovery" { throw Refused("pending", "its revocation is already pending") }
        break  // a device revokes it at once
      }
      let revokedLately = x.lastRevokeMs.map { t - $0 < approverWaitMs } ?? false
      if s.kind == "recovery", seasoned(x), !revokedLately {
        out.atOnce = false
        out.effectiveMs = signed + approverWaitMs
      }
    case "recovery.rotate":
      if s.kind != "recovery" { throw Refused("not_recovery", "a rotation is signed with the old recovery key") }
      if st.rotations.contains(where: { !$0.cancelled && $0.effectiveMs > t }) {
        throw Refused("rotation_pending", "another rotation is pending: the first in the chain wins")
      }
    case "recovery.cancel":
      if s.provisionalUntil > t { throw Refused("provisional", "a device added through recovery cancels nothing for 72 hours") }
      // a real integer: neither true nor "1" names seq 1
      guard let seq = body["seq"]?.int else { throw Refused("bad_cancel", "a cancel names a pending change by its seq, an integer") }
      if let r = st.rotations.first(where: { Int64($0.seq) == seq }) {
        guard !r.cancelled, r.effectiveMs > t else { throw Refused("bad_cancel", "nothing pending to cancel") }
        // never the recovery key, which would veto every rotation away from a leaked code
        if s.kind != "hardware" { throw Refused("bad_cancel", "a rotation is cancelled by a device, never by the recovery key") }
        out.cancels = .rotation
      } else if let r = st.revocations.first(where: { Int64($0.seq) == seq }) {
        guard !r.cancelled, !r.overtaken, r.effectiveMs > t else { throw Refused("bad_cancel", "nothing pending to cancel") }
        if !seasoned(s) { throw Refused("not_seasoned", "a revocation is cancelled by a device enrolled more than 72 hours ago") }
        out.cancels = .revocation
      } else {
        throw Refused("bad_cancel", "nothing pending to cancel")
      }
    default: break
    }
    return out
  }
}
