import CirclesCore
import Foundation

/// What a change says, in the app's own words, and whether it may be signed (spec §8.2 "The app signs only what it
/// shows"). One place: the screens draw these lines, and every signature passes `unshown` (CirclesModel.sign), so a
/// change that has no line here, or grants from something without a signed name, is never signed.
extension CirclesModel {
  /// One thing a policy says: a row of the circle's form, a line of a preset.
  public struct PolicyLine: Identifiable, Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case intent(String), contour(String), tripLead, quotes }
    public let kind: Kind
    public let title: String
    public let value: String
    /// Whether what it grants from has a name in the signed records (a contour without one reads "Unverified").
    public var named = true
    public var id: Kind { kind }
    public var text: String { value.isEmpty ? title : "\(title): \(value)" }
  }

  /// The intents this app has words for, in the order the form lists them.
  nonisolated public static let intentOrder = ["availability", "whereabouts", "plans", "meeting_request", "recommendation", "preference", "status"]

  /// The precisions of [intent], "Nothing" first; just that for one this app does not know.
  nonisolated public static func precisions(_ intent: String) -> [String] { ["none"] + (ladder[intent] ?? []) }

  /// The precisions to choose from for [intent], with [signed], the one the circle has now, even if this app has no word
  /// for it: it is shown by its id, and can stay or be taken back.
  nonisolated public static func choices(_ intent: String, signed: String?) -> [String] {
    let known = precisions(intent)
    return known + [signed].compactMap { $0 }.filter { !known.contains($0) }
  }

  /// The intents a policy's form has a row for: the ones this app has words for, then any other [signed] grants.
  nonisolated public static func intentRows(_ signed: CirclesLedger.Policy?) -> [String] {
    intentOrder + (signed?.intents ?? [:]).filter { $0.value != "none" && !intentOrder.contains($0.key) }.keys.sorted()
  }

  /// Every line of [p], built from the very policy that is signed; nil when it holds something this app cannot say.
  /// [signed]: p is the circle's signed policy itself, whose unknown parts are drawn by their ids.
  public func policyLines(_ p: CirclesLedger.Policy, signed: Bool = false) -> [PolicyLine]? {
    let granted = p.intents.filter { $0.value != "none" }
    guard signed || granted.allSatisfy({ Self.ladder[$0.key]?.contains($0.value) == true }) && Set(p.contours).count == p.contours.count else { return nil }
    return Self.intentRows(p).filter { granted[$0] != nil }.map { PolicyLine(kind: .intent($0), title: local.intent($0), value: local.precision(granted[$0]!)) }
      + p.contours.map { c in
        PolicyLine(kind: .contour(c), title: ledger.contourName(c) ?? local("card.unverified_name"), value: "", named: ledger.contourName(c) != nil)
      }
      + [PolicyLine(kind: .tripLead, title: word("tripLeadDays"), value: String(p.tripLeadDays))]
      + (p.quotesAuto ? [PolicyLine(kind: .quotes, title: word("quotesAuto"), value: "")] : [])
  }

  /// Whether [p] may be saved for a circle whose signed policy is [was] (nil: a new circle): every line can be said, and
  /// it grants from nothing without a signed name. A circle that already has such a contour, or something this app has no
  /// word for, takes only changes that widen nothing: he can always take back, one at a time.
  public func maySave(_ p: CirclesLedger.Policy, was: CirclesLedger.Policy?) -> Bool { policyRefusal(p, was: was) == nil }

  /// Why not, as the word to show.
  public func policyRefusal(_ p: CirclesLedger.Policy, was: CirclesLedger.Policy?) -> String? {
    // marked Blocked, it shares nothing at all
    if p.blocked { return nil }
    if let was, Self.widensNothing(p, from: was) { return nil }
    guard policyLines(p) != nil else { return "grant.unshown" }
    return p.contours.contains { ledger.contourName($0) == nil } ? "grant.unnamed" : nil
  }

  /// Whether [p] lets out no more than [was] does: no new contour, no intent at more detail, quotes not turned on, and
  /// no shorter wait before a trip is told (`trip_lead_days`: a trip starting within them reads as plain busy).
  nonisolated static func widensNothing(_ p: CirclesLedger.Policy, from was: CirclesLedger.Policy) -> Bool {
    // of two precisions, one of them unknown here, which lets out more can't be told: only the very same one may stay
    func noMore(_ intent: String, _ new: String, _ old: String) -> Bool {
      if new == "none" || new == old { return true }
      let known = precisions(intent)
      guard let n = known.firstIndex(of: new), let o = known.firstIndex(of: old) else { return false }
      return n <= o
    }
    return Set(p.contours).isSubset(of: Set(was.contours)) && p.contours.count <= was.contours.count
      && p.intents.allSatisfy { noMore($0.key, $0.value, was.intents[$0.key] ?? "none") }
      && (was.quotesAuto || !p.quotesAuto) && p.tripLeadDays >= was.tripLeadDays
  }

  /// The server's preset [v] as it would be signed: its contours without a signed name left out (they cannot be turned
  /// on), and nil for one this app cannot say in full.
  public func preset(_ v: Value) -> (policy: CirclesLedger.Policy, lines: [PolicyLine])? {
    var p = CirclesLedger.Policy(v)
    p.contours.removeAll { ledger.contourName($0) == nil }
    return policyLines(p).map { (p, $0) }
  }

  // MARK: the gate

  /// Why [leaf] may not be signed, as the word to show; nil when it may. [leaves]: the envelope's, so a circle named in
  /// the same Save counts as named. [content]: the Save's own content rows (a new name's text).
  func unshown(_ leaf: Value, beside leaves: [Value], content: Value?) -> String? {
    guard leaf["t"]?.string == "change" else { return nil }
    let b = leaf["body"] ?? .null, op = leaf["op"]?.string ?? ""
    func text(_ sha: Value?) -> String? { sha?.string.flatMap { OneLine.clean(content?[$0]?["text"]?.string ?? ledger.content[$0]) } }
    func named(_ nameOp: String, _ key: String, _ id: String?, _ signed: (String) -> String?) -> Bool {
      guard let id else { return false }
      if let l = leaves.first(where: { $0["op"]?.string == nameOp && $0["body"]?[key]?.string == id }) { return text(l["body"]?["name_sha"]) != nil }
      return signed(id) != nil
    }
    func circle(_ v: Value?) -> Bool { named("circle.name", "circle", v?.string, ledger.circleName) }
    func person(_ v: Value?) -> Bool { named("person.name", "person", v?.string, ledger.personName) }
    let unnamed = "grant.unnamed", unshown = "grant.unshown"
    switch op {
    case "person.name", "circle.name", "contour.name", "approver.name":
      return text(b["name_sha"]) == nil ? unnamed : nil
    case "policy.set":
      guard circle(b["circle"]) else { return unnamed }
      // the old form never carries `blocked` (desk-core refuses it, 422), and one that shares nothing would block
      // whoever is on the circle: Blocked, and a circle that shares nothing, are policy.set2 (policyLeaf)
      if b["blocked"] != nil || Ticks.sharesNothing(op: op, body: b) { return unshown }
      return policyRefusal(CirclesLedger.Policy(b), was: b["circle"]?.string.flatMap { ledger.policy($0) })
    case "policy.set2":
      guard circle(b["circle"]) else { return unnamed }
      // this form signs a policy.set2 only for a circle that shares nothing, marked Blocked or not, and only one every
      // reader reads as signed (the marker beside a tick is none)
      return Ticks.readable(b, contours: ledger.signedContours) && Ticks.sharesNothing(op: op, body: b) ? nil : unshown
    case "circle.members":
      let had = Set(b["circle"]?.string.map { ledger.members($0) } ?? [])
      let added = (b["people"]?.array ?? []).filter { !had.contains($0.string ?? "") }
      return added.isEmpty || (circle(b["circle"]) && added.allSatisfy(person)) ? nil : unnamed
    case "policy.widen":
      if b["void"]?.bool == true { return nil }
      guard person(b["person"]) else { return unnamed }
      guard Self.widensOne(b) else { return unshown }
      return b["contour"]?.string.map { ledger.contourName($0) == nil } == true ? unnamed : nil
    case "auto_switch.set":
      if b["on"]?.bool == false { return nil }
      guard b["intent"]?.string.map({ Self.ladder[$0] != nil }) == true else { return unshown }
      return circle(b["circle"]) ? nil : unnamed
    case "asker.invite", "asker.confirm":
      let who = b["person"] ?? b["asker"]?.string.flatMap { ledger.person(ofAsker: $0) }.map(Value.text)
      return person(who) ? nil : unnamed
    case "statement.mark", "quote.mark":
      let r = b["receivers"]
      let circles = r?["circles"]?.array ?? [], people = r?["people"]?.array ?? []
      // a mark taken back names no receiver that gains anything
      return b["sha256"]?.isNull == true || circles.allSatisfy(circle) && people.allSatisfy(person) ? nil : unnamed
    case "trip.confirm":
      return b["deleted"]?.bool == true || text(b["sha"]) != nil ? nil : unshown
    case "home.set":
      // a zone and hours this app can show, or nothing
      return text(b["sha"]).flatMap { CirclesHome(text: $0) }?.valid == true ? nil : unshown
    case "lift.stop":
      // only a stop that holds: a lift of anything else has nothing to show
      return b["stop"]?.string.map { stopsToLift.contains($0) } == true ? nil : unshown
    case "circle.delete", "asker.pending", "asker.nonce", "asker.revoke", "asker.suspend", "owner.name", "settings.set", "calendar.classify",
         "calendar.seen", "stop.all", "contours.set", "approver.add", "approver.revoke", "recovery.rotate", "recovery.cancel", "hold.lift",
         "asks.undo", "heads.min":
      return nil
    default:
      return unshown
    }
  }
}
