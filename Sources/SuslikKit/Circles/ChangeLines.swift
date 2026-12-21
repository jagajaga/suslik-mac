import CirclesCore
import Foundation

/// What a change says, in the app's own words, and whether it may be signed (spec §8.2 "The app signs only what it
/// shows"). One place: the screens draw these lines, and every signature passes `unshown` (CirclesModel.sign), so a
/// change that has no line here, or grants from something without a signed name, is never signed.
extension CirclesModel {
  /// One thing a policy says: a row of the circle's form, a line of a preset.
  public struct PolicyLine: Identifiable, Equatable, Sendable {
    public enum Kind: Hashable, Sendable { case intent(String), contour(String) }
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
  }

  /// Whether [p] may be saved for a circle whose signed policy is [was] (nil: a new circle): it makes a policy.set2 body
  /// every reader reads as signed, and grants from nothing without a signed name. A circle that already has such a
  /// contour takes only changes that widen nothing: he can always take back, one at a time.
  public func maySave(_ p: CirclesLedger.Policy, was: CirclesLedger.Policy?) -> Bool { policyRefusal(p, was: was) == nil }

  /// The policy.set2 body Save signs for [p] in [circle] (ticks.set2_body of its choice as signed), nil for a choice
  /// that makes none (a part that is gone or never shared, a level the registry has not).
  public func set2Body(_ circle: String, _ p: CirclesLedger.Policy) -> Value? {
    try? Ticks.set2Body(circle: circle, choice: p.ticks.signed.value, contours: ledger.signedContours)
  }

  /// What [p]'s choice lets go once signed, as every reader derives it from the body (its intents and contours); nil
  /// when it makes no body.
  public func releases(_ p: CirclesLedger.Policy) -> CirclesLedger.Policy? {
    set2Body("tc_x", p).map { CirclesLedger.Policy(set2: $0, contours: ledger.signedContours) }
  }

  /// Why not, as the word to show.
  public func policyRefusal(_ p: CirclesLedger.Policy, was: CirclesLedger.Policy?) -> String? {
    // marked Blocked, it shares nothing at all
    if p.blocked { return nil }
    guard let now = releases(p), policyLines(now) != nil else { return "grant.unshown" }
    // (a block that ends widens too: unshownEnvelope holds whom it frees to signed names, blockLines says who)
    if let was, Self.widensNothing(now, from: was) { return nil }
    return now.contours.contains { ledger.contourName($0) == nil } ? "grant.unnamed" : nil
  }

  /// Whether [p] (what a choice lets go, `releases`) lets out no more than [was] does: no new contour, no part at a
  /// finer level, no intent at more detail, quotes not turned on, and no shorter wait before a trip is told
  /// (`trip_lead_days`: a trip starting within them reads as plain busy).
  nonisolated static func widensNothing(_ p: CirclesLedger.Policy, from was: CirclesLedger.Policy) -> Bool {
    // of two precisions, one of them unknown here, which lets out more can't be told: only the very same one may stay
    func noMore(_ intent: String, _ new: String, _ old: String) -> Bool {
      if new == "none" || new == old { return true }
      let known = precisions(intent)
      guard let n = known.firstIndex(of: new), let o = known.firstIndex(of: old) else { return false }
      return n <= o
    }
    // a part's level is how much of its facts the drafter reads: no finer than it was
    let finer = p.ticks.parts.contains { part, v in
      guard case .int(let n) = v else { return false }
      guard case .int(let o)? = was.ticks.parts[part] else { return true }
      return n > o
    }
    return !finer && Set(p.contours).isSubset(of: Set(was.contours)) && p.contours.count <= was.contours.count
      && p.intents.allSatisfy { noMore($0.key, $0.value, was.intents[$0.key] ?? "none") }
      && (was.quotesAuto || !p.quotesAuto) && p.tripLeadDays >= was.tripLeadDays
  }

  // MARK: who gets what (the people list, a person's page, a circle's members)

  /// What every circle of [person]'s lets go together, as the senders take the union (sender.policy_for): each intent at
  /// the finest precision any of them has, every contour any of them has. A block is `ledger.blocking`'s to say first.
  public func together(_ person: String) -> CirclesLedger.Policy? {
    let ps = ledger.lists(of: person).compactMap { ledger.policy($0) }
    guard var out = ps.first else { return nil }
    for p in ps.dropFirst() {
      for (i, v) in p.intents where out.intents[i].map({ Ticks.rank(i, v) > Ticks.rank(i, $0) }) ?? true { out.intents[i] = v }
      for c in p.contours where !out.contours.contains(c) { out.contours.append(c) }
      out.quotesAuto = out.quotesAuto || p.quotesAuto
    }
    return out
  }

  /// A circle's tags in the list: "Tell me right away" while it is on, never on a Blocked circle (desk-core marks no
  /// blocked person's question urgent).
  public func circleTags(_ id: String) -> [String] {
    ledger.circleUrgent(id) && ledger.policy(id)?.blocked != true ? [word("urgent")] : []
  }

  /// A person's row in the people list: blocked, by the circle that blocks them ("Blocked by Close friends: gets
  /// nothing"); else their circles; else "No circle".
  public func personRowLine(_ person: String) -> String {
    if let b = ledger.blocking(person).first {
      return ServerLine.filled(word("circle.member.blocked"), ["circle": circleName(b) ?? ""]) ?? word("circle.blocks.line")
    }
    let cs = ledger.lists(of: person)
    return cs.isEmpty ? word("noCircle") : cs.compactMap(circleName).joined(separator: ", ")
  }

  /// What a person's page says they get: nothing from any circle while one blocks them (named, and never what another
  /// circle shares); nothing while they are on no circle (their questions wait); nothing of his data from circles that
  /// share nothing; else what all their circles let go together, a line each.
  public func personGetsLines(_ person: String) -> [String] {
    if let b = ledger.blocking(person).first {
      return [ServerLine.filled(word("person.blocked"), ["circles": circleName(b) ?? ""]) ?? word("circle.blocks.line")]
    }
    guard let p = together(person) else { return [word("person.noCircle")] }
    if p.sharesNothing { return [word("person.nothingOn")] }
    return (policyLines(p, signed: true) ?? []).filter { if case .intent = $0.kind { true } else { false } }.map(\.text)
  }

  /// A person on more than one list: that they get what each circle shares ("Also in Work: gets what each circle
  /// shares"), or that one of them blocks, so they get nothing from any ("Also in Work, but Close friends blocks them,
  /// …"). [shown]: the circle the line is under (the picker's). nil for someone on one list or none.
  public func personAlsoLine(_ person: String, shown: String?) -> String? {
    let cs = ledger.lists(of: person), others = cs.filter { $0 != shown }
    guard cs.count > 1, !others.isEmpty else { return nil }
    let names = others.compactMap(circleName).joined(separator: ", ")
    if let b = ledger.blocking(person).first {
      return ServerLine.filled(word("circle.several.blocked"), ["circles": names, "blocked": circleName(b) ?? ""])
    }
    return ServerLine.filled(word("circle.alsoIn"), ["circles": names])
  }

  /// Under a member of [circle] in its form, when another circle has them too: blocked there ("Blocked by Close
  /// friends: gets nothing"), or also there ("Also in Work: gets what each circle shares"). nil otherwise.
  public func memberLine(_ person: String, in circle: String?) -> String? {
    if let b = ledger.blocking(person).first(where: { $0 != circle }) {
      return ServerLine.filled(word("circle.member.blocked"), ["circle": circleName(b) ?? ""])
    }
    let others = ledger.lists(of: person).filter { $0 != circle }
    guard circle.map({ ledger.list($0).contains(person) }) == true, !others.isEmpty else { return nil }
    return ServerLine.filled(word("circle.alsoIn"), ["circles": others.compactMap(circleName).joined(separator: ", ")])
  }

  // MARK: a block, begun or ended

  /// Who is on a circle that blocks (ticks.blocks), from each circle's newest signed list as the servers read it, with
  /// what an envelope signs put over the chains: [lists] (circle.members), [blocks] (a policy, as it blocks), [deleted].
  func blockedPeople(lists: [String: [String]] = [:], blocks: [String: Bool] = [:], deleted: Set<String> = []) -> [String] {
    var out: [String] = []
    for c in ledger.circleIDs + blocks.keys.sorted() + lists.keys.sorted() where !deleted.contains(c) && (blocks[c] ?? (ledger.policy(c)?.blocked == true)) {
      for p in lists[c] ?? ledger.list(c) where !out.contains(p) { out.append(p) }
    }
    return out
  }

  /// What [leaves] sign over the chains: each list, each policy as it blocks, each circle deleted.
  static func over(_ leaves: [Value]) -> (lists: [String: [String]], blocks: [String: Bool], deleted: Set<String>) {
    var lists: [String: [String]] = [:], blocks: [String: Bool] = [:], deleted = Set<String>()
    for l in leaves where l["t"]?.string == "change" {
      let b = l["body"] ?? .null, op = l["op"]?.string ?? ""
      guard let c = b["circle"]?.string else { continue }
      switch op {
      case "circle.members": lists[c] = b["people"]?.array?.compactMap(\.string) ?? []
      case "policy.set", "policy.set2": blocks[c] = Ticks.blocks(op: op, body: b)
      case "circle.delete": deleted.insert(c)
      default: break
      }
    }
    return (lists, blocks, deleted)
  }

  /// Whom [leaves] free from a block: on a circle that blocks them now, and on none that does once they are signed
  /// (taken off a Blocked circle's list, the marker switched off, an old-form block saved with something on, a Blocked
  /// circle deleted). Each of them gets what their circles share again: it widens.
  public func freed(_ leaves: [Value]) -> [String] {
    let o = Self.over(leaves)
    let after = Set(blockedPeople(lists: o.lists, blocks: o.blocks, deleted: o.deleted))
    return blockedPeople().filter { !after.contains($0) }
  }

  /// Whom [leaves] block from now on: on no circle that blocks them now, and on one once they are signed (put on a
  /// Blocked circle's list, a circle marked Blocked). Each of them gets nothing from any circle.
  public func blocking(_ leaves: [Value]) -> [String] {
    let o = Self.over(leaves), before = Set(blockedPeople())
    return blockedPeople(lists: o.lists, blocks: o.blocks, deleted: o.deleted).filter { !before.contains($0) }
  }

  /// The block [leaves] begin, by name and counted first ("Blocked: 2 people will get nothing from any circle: Marco
  /// Rossi, Sam Okafor"); a circle marked Blocked with nobody new on it says what it does ("Blocked: its people get
  /// nothing from any circle"). nil when they begin none. [content]: the envelope's own rows (a new person's name).
  public func blockLine(_ leaves: [Value], most: Int = .max, content: Value? = nil) -> String? {
    let started = blocking(leaves)
    if !started.isEmpty {
      return ServerLine.filled(word("circle.blocking", n: started.count), ["people": names(started, most: most, leaves: leaves, content: content)])
    }
    return Self.over(leaves).blocks.contains { c, blocks in blocks && ledger.policy(c)?.blocked != true } ? word("circle.blocks.line") : nil
  }

  /// What [leaves] do to a block, as the confirmation says it, one line each: who it frees ("No longer Blocked: 1 person
  /// gets what their circles share again: Marco Rossi"), a Blocked circle unmarked with nobody in it ("No longer
  /// Blocked: Nobody is in it now"), whom it blocks from now on ("Blocked: 1 person will get nothing from any circle:
  /// Dana Whitfield"). Three names at most a line: the system's confirmation may cut a long one short.
  public func blockLines(_ leaves: [Value], content: Value? = nil) -> [String] {
    [unblockLine(leaves, most: 3), blockLine(leaves, most: 3, content: content)].compactMap { $0 }
  }

  /// The block [leaves] end, as the form and the confirmation say it, counted first ("No longer Blocked: 2 people get
  /// what their circles share again: Marco Rossi, Sam Okafor"); whoever is on no circle once they are signed is said
  /// apart (they get nothing, and their questions wait). [most]: how many names a line gives before "and N more" (the
  /// confirmation's line is short). nil when they end none.
  public func unblockLine(_ leaves: [Value], most: Int = .max) -> String? {
    let o = Self.over(leaves), freed = freed(leaves), title = word("circle.unblocked")
    if !freed.isEmpty {
      var onACircle = Set<String>()
      for c in ledger.circleIDs + o.lists.keys.sorted() where !o.deleted.contains(c) { onACircle.formUnion(o.lists[c] ?? ledger.list(c)) }
      let lines = [("circle.unblocked.line", freed.filter { onACircle.contains($0) }), ("circle.unblocked.waits", freed.filter { !onACircle.contains($0) })]
        .filter { !$0.1.isEmpty }
        .compactMap { k, people in ServerLine.filled(word(k, n: people.count), ["people": names(people, most: most)]) }
      return lines.isEmpty ? nil : "\(title): " + lines.joined(separator: "; ")
    }
    let nobody = o.blocks.contains { c, blocks in !blocks && ledger.policy(c)?.blocked == true && (o.lists[c] ?? ledger.list(c)).isEmpty }
    return nobody ? "\(title): \(word("circle.unblocked.nobody"))" : nil
  }

  /// [people]'s names, at most [most] of them: past that, the first ones and "and N more" ("Marco Rossi, Sam Okafor and
  /// 2 more"). A person [leaves] name for the first time goes by the name they sign ([content]: its row).
  func names(_ people: [String], most: Int, leaves: [Value] = [], content: Value? = nil) -> String {
    func name(_ p: String) -> String {
      let sha = leaves.first { $0["op"]?.string == "person.name" && $0["body"]?["person"]?.string == p }?["body"]?["name_sha"]?.string
      return sha.flatMap { OneLine.clean(content?[$0]?["text"]?.string) } ?? personName(p)
    }
    return capped(people.map(name), most: most)
  }

  /// [items] joined, at most [most] of them: past that, the first ones and "and N more" ("Marco Rossi, Sam Okafor and 2
  /// more"), so a line is never cut off where nobody sees.
  func capped(_ items: [String], most: Int, separator: String = ", ") -> String {
    guard items.count > most, most > 1 else { return items.joined(separator: separator) }
    let shown = items.prefix(most - 1).joined(separator: separator)
    return ServerLine.filled(word("people.more", n: items.count - (most - 1)), ["people": shown]) ?? shown
  }

  /// [reason] with what the envelope does to a block: in place of a bare "Save", and first, before anything more
  /// particular, so a confirmation that cuts its line short still says it.
  func reason(_ reason: String, _ leaves: [Value], content: Value? = nil) -> String {
    let lines = blockLines(leaves, content: content)
    guard !lines.isEmpty else { return reason }
    return (lines + (reason.isEmpty || reason == word("save") ? [] : [reason])).joined(separator: "; ")
  }

  /// Why [leaves] may not be signed as one envelope, as the word to show; nil when they may. A block that ends grants
  /// to each person it frees, so each of them has a signed name, as the confirmation names them (or one this very
  /// envelope signs).
  public func unshownEnvelope(_ leaves: [Value], content: Value?) -> String? {
    let named = freed(leaves).allSatisfy { p in
      if let l = leaves.first(where: { $0["op"]?.string == "person.name" && $0["body"]?["person"]?.string == p }) {
        return l["body"]?["name_sha"]?.string.flatMap { OneLine.clean(content?[$0]?["text"]?.string ?? ledger.content[$0]) } != nil
      }
      return ledger.personName(p) != nil
    }
    return named ? nil : "grant.unnamed"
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
      // the old form is never signed: every circle this app saves is a policy.set2 (policyLeaf), and the old form can
      // neither carry the Blocked marker (desk-core refuses it, 422) nor share nothing without blocking
      return unshown
    case "policy.set2":
      guard circle(b["circle"]) else { return unnamed }
      // only a body every reader reads as signed (the marker beside a tick is none)
      guard Ticks.readable(b, contours: ledger.signedContours) else { return unshown }
      // one that shares nothing, marked Blocked or not, grants nothing
      if Ticks.sharesNothing(op: op, body: b) { return nil }
      return policyRefusal(CirclesLedger.Policy(set2: b, contours: ledger.signedContours), was: b["circle"]?.string.flatMap { ledger.policy($0) })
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
