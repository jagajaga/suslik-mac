import CirclesCore
import Foundation

/// The four signed chains as this device verified them (spec §8.2, PROTOCOL.md §4): fetched with `GET /api/v1/logs`,
/// replayed from the genesis this device pinned, and kept on disk so the names and policies on screen come from
/// verified records offline too. Everything the circles screens trust is read here: names (from `changes` with their
/// salted content rows), circles, members and policies, widenings, switches, askers and their devices, and the heads
/// and versions a new envelope signs against.
public struct CirclesLedger: Sendable {
  public private(set) var genesis: Data?
  public private(set) var records: [String: [Data]] = [:]
  public private(set) var content: [String: String] = [:]  // hash -> text
  public internal(set) var state: Chains.State?
  /// What this device saw last: a chain behind it is a rollback (the head-behind alarm).
  public private(set) var seen = Chains.Seen()
  public private(set) var alarm: Chains.MarkCheck = .ok
  public private(set) var failure: String?

  public init() {}

  // MARK: reading the logs

  /// The `since` query of the next read: what this device already holds of each chain.
  public var since: String {
    Envelope.chains.map { "\($0):\(records[$0]?.count ?? 0)" }.joined(separator: ",")
  }

  /// Takes a `GET /api/v1/logs` answer and replays everything from the pinned genesis. A chain that does not verify, a
  /// genesis other than the pinned one, or a chain behind what this device saw leaves the verified state as it was and
  /// says why (nothing is trusted from that answer). With no pin there is nothing to replay from: the verified state
  /// goes, so no card, name or proof shows as verified, and nothing can be signed (spec §8.2 "Adding a device").
  public mutating func take(_ answer: Value, pinned: String?, now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    guard let pinned else {
      state = nil
      failure = "no pin"
      return
    }
    do {
      guard let g = answer["genesis"]?.string else { throw ProtoError("no genesis") }
      let graw = try Bytes.unb64u(g)
      var next = records
      if let from = answer["from"]?.object, let recs = answer["records"]?.object {
        for chain in Envelope.chains {
          let start = Int(from[chain]?.int ?? 1)
          let mine = next[chain] ?? []
          let new = try (recs[chain]?.array ?? []).map { try Bytes.unb64u($0.string ?? "") }
          // records from `start` on; what this device holds before that stays
          next[chain] = Array(mine.prefix(max(0, start - 1))) + new
        }
      }
      var rows = content
      for (h, row) in answer["content"]?.object ?? [:] {
        if let text = row.string.flatMap({ try? Bytes.unb64u($0) }).flatMap({ Self.contentText(h, $0) }) { rows[h] = text }
      }
      var st = try Chains.verify(genesis: graw, records: next, pinned: pinned)
      Chains.settleRotations(&st, now: now)
      let check = Chains.check(st, against: seen)
      alarm = check
      guard check == .ok else { failure = "behind"; return }
      genesis = graw
      records = next
      content = rows
      state = st
      seen = Chains.seen(st)
      failure = nil
    } catch {
      failure = "\(error)"
    }
  }

  /// The text of a content row, only of the very row a record names by [hash]: exactly {salt, text}.
  static func contentText(_ hash: String, _ raw: Data) -> String? {
    guard Bytes.hex(Bytes.sha256(raw)) == hash, let v = try? DCBOR.decode(raw), v.object?.count == 2, v["salt"] != nil else { return nil }
    return v["text"]?.string
  }

  // MARK: what a new envelope signs against

  public var heads: [String: String] { state?.heads ?? [:] }

  /// The component keys this device trusts: the genesis's own. A later `component.add` stays unpinned until the
  /// terminal's HMAC'd flow for it exists (an owner-signed record alone could carry a key desk-core chose).
  public var pinnedComponents: [String: String] {
    state?.genesis["components"]?.object?.compactMapValues(\.string) ?? [:]
  }

  public func version(_ chain: String, _ obj: String) -> Int { state?.version(chain: chain, obj: obj) ?? 0 }

  public func records(_ chain: String, op: String? = nil) -> [Chains.Record] {
    (state?.records[chain] ?? []).filter { op == nil || $0.op == op }
  }

  // MARK: names, from owner-signed records only

  public func personName(_ id: String) -> String? { name("person.name", "person", id) }
  public func circleName(_ id: String) -> String? { name("circle.name", "circle", id) }
  /// A contour's name as the owner signed it (op `contour.name`), never Memory ▸ Contours' unsigned one; nil until he has.
  public func contourName(_ id: String) -> String? { name("contour.name", "contour", id) }
  public func approverName(_ key: String) -> String? { name("approver.name", "key", key) }

  /// The newest signed name of one object, as a screen draws it; a blank one is none.
  private func name(_ op: String, _ key: String, _ id: String) -> String? {
    OneLine.clean(newest("changes", op, where: { $0.body[key]?.string == id }).flatMap { $0.body["name_sha"]?.string }.flatMap { content[$0] })
  }

  public func circleUrgent(_ id: String) -> Bool {
    newest("changes", "circle.name", where: { $0.body["circle"]?.string == id })?.body["urgent"]?.bool ?? false
  }

  public var ownerName: String? {
    newest("release", "owner.name", where: { _ in true })?.body["name"]?.string
  }

  // MARK: circles and policies (the release chain)

  /// A circle's policy, two ways. What it lets go as signed (`intents`, `contours`, `quotesAuto`: what the list and a
  /// person's page say, from the record itself), and the choice the form edits and Save signs (`ticks`: a policy.set2,
  /// the one form this app signs, ticks.set2_body). A record of the old form reads back into the registry's levels
  /// (ticks.ticks_of), and its form says so (`oldForm`) until he saves it again.
  public struct Policy: Equatable, Sendable {
    public var contours: [String] = []
    public var intents: [String: String] = [:]
    public var tripLeadDays: Int = Ticks.tripLeadDays
    public var quotesAuto = false
    /// The choice: each kind's level, each part's, and the Blocked marker.
    public var ticks = Ticks.Choice()
    /// Blocked only because an older build signed it in the old form with nothing on (ticks.blocks): nobody chose
    /// Blocked for it, so the form says why it blocks (circle.blocks.old).
    public var oldBlock = false
    /// Its newest record is the old form (policy.set): a Save signs it as the form reads it, in the registry's form.
    public var oldForm = false
    public init() {}
    public init(_ ticks: Ticks.Choice) { self.ticks = ticks }
    /// The old form (policy.set) as signed; whether it blocks is the ledger's to say (CirclesLedger.policy).
    public init(_ body: Value) {
      contours = body["contours"]?.array?.compactMap(\.string) ?? []
      intents = body["intents"]?.object?.compactMapValues(\.string) ?? [:]
      tripLeadDays = Int(body["trip_lead_days"]?.int ?? 3)
      quotesAuto = body["quotes_auto"]?.bool ?? false
    }
    /// A policy.set2 record as every reader reads it: what it releases (ticks.derive), its levels, and its marker.
    public init(set2 body: Value, contours signed: [String: Value]) {
      let d = Ticks.derive(body, contours: signed)
      contours = d.contours
      intents = d.intents.filter { $0.value != "none" }
      ticks = Ticks.ticksOf(op: "policy.set2", body: body, contours: signed)
    }
    /// Marked Blocked: anyone on the circle's list gets nothing from any circle, even from their other circles
    /// (ticks.blocks). Signed only as a policy.set2 carrying `blocked: true` with nothing ticked; read back from that
    /// marker, and from an old-form policy.set that shares nothing, so a circle saved as it reads keeps its block and
    /// only unticking Blocked ends it.
    public var blocked: Bool {
      get { ticks.blocked }
      set { ticks.blocked = newValue }
    }
    /// Whether it lets nothing go as signed: no intent above `none`, no contour.
    public var sharesNothing: Bool { intents.values.allSatisfy { $0 == "none" } && contours.isEmpty }
    /// What Save signs: marked Blocked, nothing else, whatever the form still holds (his ticks come back if he unmarks
    /// it before saving).
    public var signed: Policy {
      guard blocked else { return self }
      var p = Policy()
      p.ticks = ticks.signed
      return p
    }
    /// The same choice for Save: the same ticks as signed (what it lets go follows from them).
    public func sameSave(_ o: Policy) -> Bool { ticks.signed == o.ticks.signed }
  }

  /// Every circle the chains know and have not deleted, in the order they were named.
  public var circleIDs: [String] {
    var out: [String] = []
    for r in records("changes", op: "circle.name") { if let c = r.body["circle"]?.string, !out.contains(c) { out.append(c) } }
    for r in records("release") where Self.policyOps.contains(r.op) { if let c = r.body["circle"]?.string, !out.contains(c) { out.append(c) } }
    let deleted = Set(records("release", op: "circle.delete").compactMap { $0.body["circle"]?.string })
    return out.filter { !deleted.contains($0) }
  }

  /// A circle's policy is its newest record of either form: policy.set (the old form) or policy.set2.
  static let policyOps: Set<String> = ["policy.set", "policy.set2"]

  /// A circle's newest policy record, read back as every reader reads it: a policy.set2 as what it releases with its
  /// marker, a policy.set as signed; either blocked when it blocks (ticks.blocks: the marker, or an old form that
  /// shares nothing).
  public func policy(_ circle: String) -> Policy? {
    guard let r = records("release").last(where: { Self.policyOps.contains($0.op) && $0.body["circle"]?.string == circle }) else { return nil }
    let signed = signedContours
    var p = r.op == "policy.set2" ? Policy(set2: r.body, contours: signed) : Policy(r.body)
    p.ticks = Ticks.ticksOf(op: r.op, body: r.body, contours: signed)
    p.oldBlock = p.blocked && r.op == "policy.set"
    p.oldForm = r.op == "policy.set"
    return p
  }

  /// A circle's newest signed list as the servers read it, before one-circle-per-person (`members`): someone a newer
  /// list of another circle also holds is still on it, and still blocked by it.
  public func list(_ circle: String) -> [String] {
    records("release", op: "circle.members").last { $0.body["circle"]?.string == circle }?.body["people"]?.array?.compactMap(\.string) ?? []
  }

  /// A circle's people: its newest signed list, as every reader folds it. Circles are independent sets: someone a newer
  /// list of another circle also holds is on both, gets what each allows, and nothing at all if one of them blocks. A
  /// list is never read through another circle's, so nothing re-signed from it drops anyone (`list` is the same).
  public func members(_ circle: String) -> [String] { list(circle) }

  /// Every circle whose newest signed list holds [person]. More than one when a list was signed without taking them off
  /// the one before: the servers then release nothing to them (PROTOCOL.md "How readers fold the release chain").
  public func lists(of person: String) -> [String] {
    let lists = records("release", op: "circle.members")
    return circleIDs.filter { c in lists.last { $0.body["circle"]?.string == c }?.body["people"]?.array?.contains(.text(person)) == true }
  }

  /// The first of [person]'s circles (`lists(of:)` has them all).
  public func circle(of person: String) -> String? { lists(of: person).first }

  /// The circles of [person]'s that block (ticks.blocks): with any, they get nothing from any circle.
  public func blocking(_ person: String) -> [String] { lists(of: person).filter { policy($0)?.blocked == true } }

  public struct Widening: Equatable, Sendable {
    public var person: String
    public var intent: String?
    public var contour: String?
    public var precision: String?
    public var fromAsk: String?
    public var obj: String
  }

  /// A person's standing widenings (Remember), newest record per obj, without the voided and the one-off ones.
  public func widenings(_ person: String) -> [Widening] {
    var byObj: [String: Chains.Record] = [:]
    for r in records("release", op: "policy.widen") where r.body["person"]?.string == person { byObj[r.obj] = r }
    return byObj.values.sorted { $0.seq < $1.seq }.compactMap { r in
      let b = r.body
      guard b["void"]?.bool != true, b["once"]?.bool != true else { return nil }
      return Widening(person: person, intent: b["intent"]?.string, contour: b["contour"]?.string, precision: b["precision"]?.string,
                      fromAsk: b["from_ask"]?.string, obj: r.obj)
    }
  }

  /// Phase 3: the owner's switch per circle × intent, off unless a newest record says on.
  public func autoOn(_ circle: String, _ intent: String) -> Bool {
    newest("release", "auto_switch.set", where: { $0.obj == "auto:\(circle):\(intent)" })?.body["on"]?.bool ?? false
  }

  /// The intents whose switch is on in [circle], by their newest records.
  public func autoOnIntents(_ circle: String) -> [String] {
    var on: [String: Bool] = [:]
    let prefix = "auto:\(circle):"
    for r in records("release", op: "auto_switch.set") where r.obj.hasPrefix(prefix) { on[String(r.obj.dropFirst(prefix.count))] = r.body["on"]?.bool ?? false }
    return on.filter { $0.value && !$0.key.isEmpty }.keys.sorted()
  }

  /// Whether any circle answers any intent by itself: the newest switch of some circle and intent is on.
  public var autoOnAnywhere: Bool {
    var on: [String: Bool] = [:]
    for r in records("release", op: "auto_switch.set") { on[r.obj] = r.body["on"]?.bool ?? false }
    return on.values.contains(true)
  }

  /// The contours as last signed in `contours.set` (a contour not in it counts as unsorted).
  public var signedContours: [String: Value] {
    guard let r = newest("release", "contours.set", where: { _ in true }) else { return [:] }
    var out: [String: Value] = [:]
    for c in r.body["contours"]?.array ?? [] { if let id = c["id"]?.string { out[id] = c } }
    return out
  }

  // MARK: calendars and trips

  /// How he sorted a calendar (`calendar.classify`): mine, shared or not_mine; nil while he has not.
  public func calendarClass(_ id: String) -> String? {
    newest("changes", "calendar.classify", where: { $0.body["calendar"]?.string == id })?.body["class"]?.string
  }

  /// A trip as he signed it: its dates, country and city from the content row its record names; nil fields when this
  /// device does not have that row.
  public struct Trip: Identifiable, Equatable, Sendable {
    public let id: String
    public let from: String?
    public let to: String?
    public let country: String?
    public let city: String?
  }

  /// The standing trips, newest record per trip, in the order they start.
  public var trips: [Trip] {
    var byObj: [String: Chains.Record] = [:]
    for r in records("release", op: "trip.confirm") { byObj[r.obj] = r }
    return byObj.values.filter { $0.body["deleted"]?.bool != true }.compactMap { r in
      guard let id = r.body["trip"]?.string else { return nil }
      let t = r.body["sha"]?.string.flatMap { content[$0] }.flatMap { try? Value.parse(json: Data($0.utf8)) }
      return Trip(id: id, from: t?["from"]?.string, to: t?["to"]?.string, country: OneLine.clean(t?["country"]?.string), city: OneLine.clean(t?["city"]?.string))
    }.sorted { ($0.from ?? "", $0.id) < ($1.from ?? "", $1.id) }
  }

  // MARK: askers and their devices (the askers chain)

  public enum DeviceState: String, Sendable { case pending, nonceSent, confirmed, revoked }

  /// The person an asker was invited for.
  public func person(ofAsker asker: String) -> String? { askerFold[asker]?.person }

  /// [person]'s askers, in the order they were first invited (a malformed invite names nobody).
  public func askers(of person: String) -> [String] {
    let fold = askerFold
    var seen: Set<String> = []
    return records("askers").compactMap { r -> String? in
      guard r.op == "asker.invite" || r.op == "asker.peer" else { return nil }
      let id = r.op == "asker.peer" ? r.obj : r.body["asker"]?.string ?? ""
      guard fold[id]?.person == person, seen.insert(id).inserted else { return nil }
      return id
    }
  }

  /// An asker as the askers chain folds it (PROTOCOL.md §4; frontdesk/vectors/askers-fold.json): the same in every
  /// reader. A device goes pending, nonce sent, confirmed, one record each and in that order; a whole-asker revoke
  /// revokes its devices, and one registered while it is revoked is revoked; a re-invite, or a repeated `asker.peer`,
  /// clears `revoked` and keeps the devices and the suspension; an `asker.invite` whose leaf obj is not its body's
  /// asker is malformed and changes nothing; `asker.suspend` needs a boolean `on` (without one it changes nothing).
  /// A record signed in a batch of decisions (`asks.decide`) is on the chain and changes nothing; a device that
  /// `asker.pending`, `asker.nonce` or `asker.confirm` names under two askers is revoked under both, and stays so; an
  /// `asker.revoke` naming a device of a peer asker revokes the whole peer.
  public struct Asker: Equatable, Sendable {
    public var person: String?
    public var revoked = false
    public var suspended = false
    public var creds: [String: DeviceState] = [:]
    /// A peer asker (federation, `asker.peer`).
    public var peer = false
  }

  /// Every asker, folded from the askers chain in order. Records for an asker never invited change nothing.
  public var askerFold: [String: Asker] {
    var out: [String: Asker] = [:]
    for r in records("askers") {
      // a batch of decisions carries no asker changes (§2): such a record is on the chain and changes nothing
      if r.env["op"]?.string == "asks.decide" { continue }
      // a peer asker (federation) is named by its leaf's obj; every other record by its body's asker
      guard let id = r.op == "asker.peer" ? r.obj : r.body["asker"]?.string, !id.isEmpty else { continue }
      if r.op == "asker.invite" || r.op == "asker.peer" {
        if r.op == "asker.invite", r.obj != id { continue }
        var a = out[id] ?? Asker()
        a.person = r.body["person"]?.string
        a.revoked = false
        if r.op == "asker.peer" { a.peer = true }
        out[id] = a
        continue
      }
      guard var a = out[id] else { continue }
      // a device is named only by exactly 64 lowercase hex: any other value names none (a revoke carrying one is whole)
      let cred = r.body["cred_sha256"]?.string.flatMap { Self.credOK($0) ? $0 : nil }
      // one device under two askers: revoked under both, for good
      if let cred, ["asker.pending", "asker.nonce", "asker.confirm"].contains(r.op),
         case let others = out.filter({ $0.key != id && $0.value.creds[cred] != nil }).map(\.key), !others.isEmpty {
        for o in others { out[o]?.creds[cred] = .revoked }
        a.creds[cred] = .revoked
        out[id] = a
        continue
      }
      switch r.op {
      case "asker.pending": if let cred, a.creds[cred] != .revoked { a.creds[cred] = a.revoked ? .revoked : a.creds[cred] ?? .pending }
      case "asker.nonce": if let cred, a.creds[cred] == .pending || a.creds[cred] == .nonceSent { a.creds[cred] = .nonceSent }
      case "asker.confirm": if let cred, a.creds[cred] == .nonceSent { a.creds[cred] = .confirmed }
      case "asker.revoke":
        // a peer has no devices of its own to revoke one by one: naming one revokes the whole peer
        if let cred, !a.peer { a.creds[cred] = .revoked } else { a.revoked = true; for k in a.creds.keys { a.creds[k] = .revoked } }
      case "asker.suspend": if let on = r.body["on"]?.bool { a.suspended = on }
      default: break
      }
      out[id] = a
    }
    return out
  }

  /// proto.cred_ok: a credential hash is exactly 64 lowercase hex.
  static func credOK(_ s: String) -> Bool { s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) } }

  /// Each credential hash of [asker] with its state.
  public func devices(_ asker: String) -> [String: DeviceState] { askerFold[asker]?.creds ?? [:] }

  public func askerRevoked(_ asker: String) -> Bool { askerFold[asker]?.revoked ?? false }

  /// Answers to a suspended asker wait until the owner lifts it (`asker.suspend` on: false).
  public func askerSuspended(_ asker: String) -> Bool { askerFold[asker]?.suspended ?? false }

  /// The nonce this device signed for a credential (to work the code out when the owner types it).
  public func nonce(_ asker: String, cred: String) -> String? {
    records("askers", op: "asker.nonce").last { $0.body["asker"]?.string == asker && $0.body["cred_sha256"]?.string == cred }?.body["nonce"]?.string
  }

  // MARK: approvers

  /// Every Stop all that still holds, oldest first: each until a `lift.stop` names its record. Two can stand at once (two
  /// of his devices, or two taps).
  public var standingStops: [String] {
    let lifted = Set(records("release", op: "lift.stop").compactMap { $0.body["stop"]?.string })
    return records("release", op: "stop.all").map(\.hash).filter { !lifted.contains($0) }
  }
  public var stopAll: Bool { !standingStops.isEmpty }

  func newest(_ chain: String, _ op: String, where ok: (Chains.Record) -> Bool) -> Chains.Record? {
    records(chain, op: op).last(where: ok)
  }

  // MARK: on disk

  struct Kept: Codable {
    var genesis: Data?
    var records: [String: [Data]]
    var content: [String: String]
    var seen: Chains.Seen
  }

  /// Saved in the account's folder (excluded from backups: AccountFiles marks it).
  public func save(to url: URL) {
    let k = Kept(genesis: genesis, records: records, content: content, seen: seen)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(k) {
      try? d.write(to: url, options: [.atomic, KeptFile.protection])
      var u = url
      var rv = URLResourceValues()
      rv.isExcludedFromBackup = true
      try? u.setResourceValues(rv)
    }
  }

  /// What this device kept, replayed again from the pinned genesis (a file changed on disk does not verify either).
  public static func load(from url: URL, pinned: String?) -> CirclesLedger {
    var l = CirclesLedger()
    guard let d = try? Data(contentsOf: url), let k = try? JSONDecoder().decode(Kept.self, from: d), let g = k.genesis else { return l }
    l.seen = k.seen
    l.take(.object(["genesis": .text(Bytes.b64u(g)), "from": .object(Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, Value.int(1)) })),
                    "records": .object(k.records.mapValues { .array($0.map { .text(Bytes.b64u($0)) }) }),
                    "content": .object([:])]), pinned: pinned)
    l.content = k.content
    return l
  }
}
