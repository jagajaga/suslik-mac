import CirclesCore
import Foundation

/// The salted content row a name or a trip rides in (`log/content/`): its hash is hex(sha256(dCBOR({salt, text}))).
public struct ContentRow: Sendable {
  public let hash: String
  public let row: Value
  public init(_ text: String) {
    row = ["salt": .text(Bytes.salt()), "text": .text(text)]
    hash = (try? Bytes.dhash(row)) ?? ""
  }
}

/// Ids made by the app (docs/API.md "Ids"): a prefix and 8 base32 characters, never derived from a name.
public enum CircleID {
  public static func make(_ prefix: String) -> String {
    let a = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    return prefix + String(Bytes.random(8).map { a[Int($0) & 31] })
  }
}

extension CirclesModel {
  func leaf(_ chain: String, _ op: String, _ obj: String, _ body: Value) -> Value {
    Envelope.changeLeaf(chain: chain, op: op, obj: obj, baseVersion: ledger.version(chain, obj), body: body)
  }

  /// An envelope's op is its first leaf's op (docs/API.md "Signed changes"): desk-core refuses any other.
  static func op(_ leaves: [Value]) -> String { leaves.first?["op"]?.string ?? "" }

  static func content(_ rows: [ContentRow]) -> [String: Value] {
    rows.isEmpty ? [:] : ["content": .object(Dictionary(uniqueKeysWithValues: rows.map { ($0.hash, $0.row) }))]
  }

  // MARK: trust circles (spec §6, Settings ▸ Circles)

  /// A new circle: its name (changes), its policy (release) and its members, one Save, one confirmation. A Blocked one
  /// is never urgent (desk-core marks no blocked person's question urgent).
  @discardableResult
  public func createCircle(name: String, urgent: Bool, policy: CirclesLedger.Policy, members: [String]) async -> String? {
    let id = CircleID.make("tc_")
    let row = ContentRow(name)
    var leaves = [leaf("changes", "circle.name", "circle:\(id)", ["circle": .text(id), "name_sha": .text(row.hash), "urgent": .bool(urgent && !policy.blocked)]),
                  policyLeaf(id, policy)]
    // people of another circle come in a change of their own, once this circle is there
    let leaving = leaving(members, for: id)
    if !members.isEmpty, leaving.isEmpty { leaves.append(membersLeaf(id, members)) }
    let done = await signed(op: Self.op(leaves), leaves: leaves, path: "api/v1/trust-circles", extra: Self.content([row]), target: id, reason: word("save"))
    if done.kept, !leaving.isEmpty { await signMove(members, to: id, leaving: leaving, target: id) }
    await loadCircles()
    return done.kept ? id : nil
  }

  /// A circle's policy as Save signs it: always a policy.set2 (ticks.set2_body of the choice as signed), the one form
  /// every circle is saved in. Marked Blocked: `blocked: true` and nothing ticked, the one record that blocks
  /// (ticks.blocks); sharing nothing, unmarked: no marker, so it blocks no one. A choice that makes no body (a part
  /// gone or never shared) signs one no reader takes, which the gate (`unshown`) refuses: nothing is sent.
  func policyLeaf(_ id: String, _ p: CirclesLedger.Policy) -> Value {
    leaf("release", "policy.set2", "policy:\(id)", set2Body(id, p) ?? ["circle": .text(id)])
  }

  /// The automatic-answer switches a Save of [p] turns off in the same envelope: each one on that the circle will no
  /// longer let go of, and every one on when it is marked Blocked or was (its switches were hidden while it blocked:
  /// unblocking never turns automatic answers back on by itself). Each is an `auto_switch.set` with `on: false`.
  func autoOffLeaves(_ id: String, _ p: CirclesLedger.Policy) -> [Value] {
    let keep: Set<String> = p.blocked || ledger.policy(id)?.blocked == true ? []
      : Set(Ticks.grants(p.ticks.signed, contours: ledger.signedContours).filter { $0.value != "none" }.keys).intersection(Ticks.automatic)
    return ledger.autoOnIntents(id).filter { !keep.contains($0) }.map { i in
      leaf("release", "auto_switch.set", "auto:\(id):\(i)", ["circle": .text(id), "intent": .text(i), "on": false])
    }
  }

  /// A circle's Save: whichever of its name, policy and members changed, in one envelope; people who leave another circle
  /// for this one in a second, which names both circles (the circle's own route takes no other circle's list). A policy
  /// signs with it every automatic-answer switch it ends (`autoOffLeaves`), and "Tell me right away" goes off with a
  /// block, begun or ended: a Blocked circle's questions are never urgent, and unblocking never turns it back on.
  public func saveCircle(_ id: String, name: String?, urgent: Bool?, policy: CirclesLedger.Policy?, members: [String]?) async {
    var urgent = urgent
    if let policy, policy.blocked || ledger.policy(id)?.blocked == true {
      if policy.blocked { urgent = urgent ?? ledger.circleUrgent(id) ? false : urgent }
      else if urgent == nil, ledger.circleUrgent(id) { urgent = false }
    }
    var leaves: [Value] = []
    var rows: [ContentRow] = []
    if name != nil || urgent != nil {
      let row = ContentRow(name ?? ledger.circleName(id) ?? "")
      rows.append(row)
      leaves.append(leaf("changes", "circle.name", "circle:\(id)", ["circle": .text(id), "name_sha": .text(row.hash),
                                                                      "urgent": .bool(urgent ?? ledger.circleUrgent(id))]))
    }
    if let policy { leaves.append(policyLeaf(id, policy)) }
    let leaving = joining(members ?? [], id)
    if let members, leaving.isEmpty { leaves.append(membersLeaf(id, members)) }
    if let policy { leaves += autoOffLeaves(id, policy) }
    var go = true
    if !leaves.isEmpty {
      let alone = Self.op(leaves) == "circle.members"
      go = await signed(op: Self.op(leaves), leaves: leaves, method: alone ? "PUT" : "PATCH", path: "api/v1/trust-circles/\(id)" + (alone ? "/members" : ""),
                        extra: Self.content(rows), target: id, reason: word("save")).kept
    }
    if let members, !leaving.isEmpty, go { await signMove(members, to: id, leaving: leaving, target: id) }
    await loadCircles()
  }

  /// What a circle's Save would sign over its policy and the lists (the people it takes from other circles' lists too),
  /// so the form says what it does to a block before he saves. Nothing is signed here. [id] nil: a circle being made.
  public func saveLeaves(_ id: String?, policy: CirclesLedger.Policy?, members: [String]?) -> [Value] {
    let c = id ?? "tc_NEW"
    var leaves = policy.map { [policyLeaf(c, $0)] } ?? []
    if let members {
      let leaving = joining(members, id)
      var old: [String] = []
      for l in leaving where !old.contains(l.circle) { old.append(l.circle) }
      leaves += old.map { o in membersLeaf(o, ledger.list(o).filter { p in !leaving.contains { $0.person == p && $0.circle == o } }) }
      leaves.append(membersLeaf(c, members))
    }
    if let id, let policy { leaves += autoOffLeaves(id, policy) }
    return leaves
  }

  /// The leaves deleting [id] signs.
  public func deleteLeaves(_ id: String) -> [Value] { [leaf("release", "circle.delete", "circle:\(id)", ["circle": .text(id)])] }

  public func deleteCircle(_ id: String) async {
    await signedWrite(op: "circle.delete", leaves: deleteLeaves(id), method: "DELETE",
                      path: "api/v1/trust-circles/\(id)", target: id, reason: word("save"))
    await loadCircles()
  }

  /// Phase 3: the switch for [intent] in [circle]. Off also goes on the direct path.
  public func setAuto(_ circle: String, _ intent: String, on: Bool) async {
    let obj = "auto:\(circle):\(intent)"
    await signedWrite(op: "auto_switch.set", leaves: [leaf("release", "auto_switch.set", obj, ["circle": .text(circle), "intent": .text(intent), "on": .bool(on)])],
                      method: "PUT", path: "api/v1/trust-circles/\(circle)/auto", target: obj, reason: word("autoSwitch"), narrowing: !on)
    await loadCircles()
  }

  /// A widening removed from a person's page (a narrowing: queued offline too).
  public func removeWidening(_ w: CirclesLedger.Widening) async {
    await signedWrite(op: "policy.widen", leaves: [voidLeaf(w)], path: "api/v1/circles/changes", target: w.obj, reason: word("save"))
  }

  private func voidLeaf(_ w: CirclesLedger.Widening) -> Value {
    leaf("release", "policy.widen", w.obj, ["person": .text(w.person), "intent": w.intent.map(Value.text) ?? .null, "contour": w.contour.map(Value.text) ?? .null,
                                            "precision": w.precision.map(Value.text) ?? .null, "from_ask": .null, "once": false, "void": true])
  }

  // MARK: who is in which circle (one circle per person)

  private func membersLeaf(_ circle: String, _ people: [String]) -> Value {
    leaf("release", "circle.members", "members:\(circle)", ["circle": .text(circle), "people": .array(people.map { .text($0) })])
  }

  /// A person who has to leave [circle] because another takes them.
  public struct Leaving: Hashable, Sendable {
    public var person: String
    public var circle: String
  }

  /// The circles whose signed lists still hold one of [people], beside [circle] itself. The servers read circles as
  /// independent lists (someone on two gets what each shares, nothing if one blocks), but this app puts a person it
  /// places in one circle: each list they leave is signed without them in the same Save, and said ("Dana leaves
  /// “Work”"), never dropped unseen.
  public func leaving(_ people: [String], for circle: String?) -> [Leaving] {
    people.flatMap { p in ledger.lists(of: p).filter { $0 != circle }.map { Leaving(person: p, circle: $0) } }
  }

  /// Who of [members] the circle's Save takes out of other circles: only those it adds to [circle]'s list. Someone
  /// already on it and on another list too stays on both, whatever else the Save changes.
  public func joining(_ members: [String], _ circle: String?) -> [Leaving] {
    let had = circle.map { ledger.list($0) } ?? []
    return leaving(members.filter { !had.contains($0) }, for: circle)
  }

  /// "Dana leaves “Work”": under the tick that does it, and in the confirmation.
  public func leavingLine(_ l: Leaving) -> String {
    ServerLine.filled(word("circle.leaves"), ["person": personName(l.person), "circle": circleName(l.circle) ?? local("card.unverified_name")]) ?? ""
  }

  /// [people] as the whole list of [circle] (nil: no circle), with the lists they leave, each old circle once and first,
  /// and then what was remembered for those who are new in it taken back.
  @discardableResult
  private func signMove(_ people: [String], to circle: String?, leaving: [Leaving], target: String) async -> Written {
    var old: [String] = []
    for l in leaving where !old.contains(l.circle) { old.append(l.circle) }
    var leaves = old.map { c in membersLeaf(c, ledger.list(c).filter { p in !leaving.contains { $0.person == p && $0.circle == c } }) }
    if let circle {
      let had = ledger.list(circle)
      leaves.append(membersLeaf(circle, people))
      leaves += people.filter { !had.contains($0) }.flatMap { ledger.widenings($0) }.map(voidLeaf)
    }
    // the system's sheet takes a few lines whole: the screen that asked lists every one (moveLines)
    let said = capped(leaving.map(leavingLine).filter { !$0.isEmpty }, most: 3, separator: "; ")
    return await signed(op: Self.op(leaves), leaves: leaves, path: "api/v1/circles/changes", target: target, reason: said.isEmpty ? word("save") : said)
  }

  // MARK: people who can ask (spec §9.1)

  /// "Invite someone new": a person in the front desk's own records, with the name he typed, in [circle] (or none).
  @discardableResult
  public func newPerson(name: String, circle: String?) async -> String? {
    let id = CircleID.make("pe_")
    let row = ContentRow(name)
    var leaves = [leaf("changes", "person.name", "person:\(id)", ["person": .text(id), "name_sha": .text(row.hash)])]
    if let circle {
      // the list as signed, whoever else it holds
      let people = ledger.list(circle) + [id]
      leaves.append(leaf("release", "circle.members", "members:\(circle)", ["circle": .text(circle), "people": .array(people.map { .text($0) })]))
    }
    let v = await signedWrite(op: Self.op(leaves), leaves: leaves, path: "api/v1/circles/people", extra: Self.content([row]), target: id, reason: word("save"))
    await loadAskers()
    return v != nil || queue.isPending(id) ? id : nil
  }

  /// A person moved to [circle] (nil: no circle), in one envelope with the circles they leave.
  public func move(_ person: String, to circle: String?) async {
    let leaving = leaving([person], for: circle), had = circle.map { ledger.list($0) } ?? []
    guard !leaving.isEmpty || circle != nil && !had.contains(person) else { return }
    await signMove(had.contains(person) ? had : had + [person], to: circle, leaving: leaving, target: person)
    await loadAskers()
  }

  /// What moving [person] to [circle] signs (nothing is signed here): each list they leave, and the one they join.
  public func moveLeaves(_ person: String, to circle: String?) -> [Value] {
    let leaving = leaving([person], for: circle), had = circle.map { ledger.list($0) } ?? []
    guard !leaving.isEmpty || circle != nil && !had.contains(person) else { return [] }
    var leaves = Set(leaving.map(\.circle)).sorted().map { c in membersLeaf(c, ledger.list(c).filter { $0 != person }) }
    if let circle { leaves.append(membersLeaf(circle, had.contains(person) ? had : had + [person])) }
    return leaves
  }

  /// What the person page says before a move is signed, every line whole: what it does to a block (whom it frees, or
  /// that they will get nothing from any circle), and each circle they leave. Empty when there is nothing to say.
  public func moveLines(_ person: String, to circle: String?) -> [String] {
    let leaves = moveLeaves(person, to: circle)
    return [unblockLine(leaves), blockLine(leaves)].compactMap { $0 } + leaving([person], for: circle).map(leavingLine)
  }

  /// What "Invite someone new" says before it signs, when [circle] blocks: the person by the name he typed will get
  /// nothing from any circle. nil otherwise.
  public func newPersonLine(name: String, circle: String?) -> String? {
    guard let circle, ledger.policy(circle)?.blocked == true else { return nil }
    let shown = OneLine.clean(name) ?? ""
    return ServerLine.filled(word("circle.blocking", n: 1), ["people": shown.isEmpty ? local("card.unverified_name") : shown])
  }

  /// The asker an invite for [person] names: the one they have, so a re-invite replaces its token (cutting the old
  /// link off and keeping their devices and any suspension), and a new id only for their very first invite. A peer
  /// asker is no invite's.
  public func askerID(for person: String) -> String {
    let fold = ledger.askerFold
    return ledger.askers(of: person).last { fold[$0]?.peer != true } ?? CircleID.make("as_")
  }

  /// The person page's invite button: desk-core's "invite" for the first, "asker.reinvite" once they have an asker
  /// (every invite signs a new token; nothing re-shares an old link).
  public func inviteWord(_ person: String) -> String {
    let fold = ledger.askerFold
    return word(ledger.askers(of: person).contains { fold[$0]?.peer != true } ? "asker.reinvite" : "invite")
  }

  /// An invite for [person] (needs the server: refused offline). → the link the app built itself, with the token in
  /// the fragment (`https://<host>/#i=<asker>&t=<token>&f=<fingerprint>`); the token never reaches a server. The
  /// owner's name (`&n=`) is not signed: the page shows it with `named(_:_:)`, which he may edit there.
  public func invite(_ person: String) async -> URL? {
    guard let host = askerHost, let fp = ledger.state?.fingerprint else { notice = Notice(text: word("needsServer"), bad: true); return nil }
    let asker = askerID(for: person)
    let token = Bytes.random(16)
    let expires = now() + 7 * 86_400_000
    let body: Value = ["asker": .text(asker), "person": .text(person), "token_sha256": .text(Bytes.hex(Bytes.sha256(token))),
                       "expires_at": .int(expires), "fingerprint": .text(fp)]
    let v = await signedWrite(op: "asker.invite", leaves: [leaf("askers", "asker.invite", asker, body)], path: "api/v1/askers/invites",
                              target: asker, reason: word("invite"), queueOffline: false)
    guard v != nil else { return nil }
    let link = Self.inviteLink(host: v?["host"]?.string ?? host, asker: asker, token: token, fingerprint: fp)
    invites[asker] = link
    await loadAskers()
    return link
  }

  public static func inviteLink(host: String, asker: String, token: Data, fingerprint: String) -> URL? {
    URL(string: "https://\(host)/#i=\(asker)&t=\(Bytes.b64u(token))&f=\(fingerprint)")
  }

  /// [link] carrying [name] as its fragment's `n` (PROTOCOL, the invite link): after the signed invite's fields, any
  /// earlier `n` replaced, left out when the name cleans to nothing. Unsigned, so an edit needs no new signature.
  public static func named(_ link: URL, _ name: String) -> URL {
    guard var c = URLComponents(url: link, resolvingAgainstBaseURL: false) else { return link }
    var fields = (c.fragment ?? "").split(separator: "&").filter { !$0.hasPrefix("n=") }.map(String.init)
    if let n = InviteName.field(name) { fields.append("n=\(n)") }
    c.fragment = fields.joined(separator: "&")
    return c.url ?? link
  }

  /// The name an invite carries to start with: his display name for askers (the signed owner.name, else the
  /// settings' owner_name).
  public var inviteName: String { ledger.ownerName ?? settingsAnswer?["owner_name"]?["value"]?.string ?? "" }

  /// Commit before reveal (spec §9.1 point 5): the credential hash is signed first (`asker.pending`), and only then a
  /// fresh 64-bit nonce (`asker.nonce`), both in one envelope, so nothing can be tuned to match the code.
  public func sendNonce(asker: String, credSHA256: String) async {
    let obj = asker
    let base = ledger.version("askers", obj)
    let nonce = Bytes.b64u(Bytes.random(8))
    var leaves: [Value] = []
    if ledger.devices(asker)[credSHA256] == nil {
      leaves.append(Envelope.changeLeaf(chain: "askers", op: "asker.pending", obj: obj, baseVersion: base,
                                        body: ["asker": .text(asker), "cred_sha256": .text(credSHA256)]))
    }
    leaves.append(Envelope.changeLeaf(chain: "askers", op: "asker.nonce", obj: obj, baseVersion: base + leaves.count,
                                      body: ["asker": .text(asker), "cred_sha256": .text(credSHA256), "nonce": .text(nonce), "ts": .int(now())]))
    await signedWrite(op: Self.op(leaves), leaves: leaves, path: "api/v1/askers/\(asker)/nonce", target: asker, reason: word("sendNumber"))
    await loadAskers()
  }

  /// The code the asker reads out, checked here against the credential and the nonce this device signed; only a match
  /// signs `asker.confirm`. → false when it does not match (nothing is signed).
  public func confirmDevice(asker: String, credSHA256: String, credPub: String, typed: String) async -> Bool {
    guard (try? Asker.credentialHash(credPub)) == credSHA256, let nonce = ledger.nonce(asker, cred: credSHA256),
      let code = try? Asker.confirmationCode(credPub: credPub, askerID: asker, nonce: nonce),
      code == typed.filter(\.isNumber)
    else { return false }
    let obj = asker
    await signedWrite(op: "asker.confirm", leaves: [leaf("askers", "asker.confirm", obj, ["asker": .text(asker), "cred_sha256": .text(credSHA256)])],
                      path: "api/v1/askers/\(asker)/confirm", target: asker, reason: word("confirmDevice"))
    await loadAskers()
    return true
  }

  /// Revoke an asker, or one of its devices: a narrowing, posted on the direct path too, queued offline.
  public func revoke(asker: String, credSHA256: String? = nil) async {
    let obj = asker
    let q = credSHA256.map { "?device=\($0)" } ?? ""
    await signedWrite(op: "asker.revoke", leaves: [leaf("askers", "asker.revoke", obj, ["asker": .text(asker), "cred_sha256": credSHA256.map(Value.text) ?? .null])],
                      method: "DELETE", path: "api/v1/askers/\(asker)\(q)", kind: .narrow, target: asker, reason: word("revoke"), narrowing: true)
    await loadAskers()
  }

  /// "What would Dana get for…?": the canonical ask he typed, signed under op `preview` (one text leaf), drafted by
  /// desk-core exactly as a real ask and sent nowhere (needs the server). → the card, checked like any other.
  public func preview(_ person: String, text: String, lang: String, tz: String) async -> AskCard? {
    let ask: Value = ["text": .text(text.precomposedStringWithCanonicalMapping), "owner_only": false, "lang": .text(lang), "tz": .text(tz)]
    guard canApprove, let sha = try? Asker.askSHA256(ask) else { return nil }
    do {
      let (s, _) = try await sign(op: "preview", leaves: [["t": "text", "salt": .text(Bytes.salt()), "sha256": .text(sha)]], reason: word("preview"))
      var body = s.wire.object ?? [:]
      body["ask"] = ask
      let d = try await backend.sectionsData("POST", "api/v1/circles/people/\(person)/preview", query: [], body: Value.object(body).jsonData)
      let v = try Value.parse(json: d)
      learn(v)
      let item: Value = ["card": v["card"] ?? .null, "card_sha256": v["card_sha256"] ?? .null]
      return AskCard(item: item, context: AskCard.Context(ledger: ledger, credPubs: credPubs, host: askerHost, today: today(), now: now()))
    } catch ApproverDevice.Failure.cancelled {
      return nil
    } catch {
      notice = Notice(text: (error as? GatewayError).map { $0.isNetwork ? needsServer : PlainReason.of($0) } ?? PlainReason.of(error), bad: true)
      return nil
    }
  }

  // MARK: Settings ▸ Circles (one Save, one envelope, `POST /api/v1/circles/changes`)

  public func setOwnerName(_ name: String, lang: String) async {
    await signedWrite(op: "owner.name", leaves: [leaf("release", "owner.name", "owner.name", ["name": .text(name), "lang": .text(lang)])],
                      path: "api/v1/circles/changes", target: "owner.name", reason: word("save"))
    await loadSettings()
  }

  public func setSetting(_ key: String, _ value: Value) async {
    await signedWrite(op: "settings.set", leaves: [leaf("changes", "settings.set", "settings:\(key)", ["key": .text(key), "value": value])],
                      path: "api/v1/circles/changes", target: "settings:\(key)", reason: word("save"))
    await loadSettings()
  }

  /// A calendar's class from Settings: only one a verified digest question named on this device, so he reads which
  /// calendar it is; a wrong tap is put right the same way.
  public func classifyCalendar(_ id: String, _ cls: String) async {
    guard digestMemory.calendars[id] != nil, DigestQuestion.classes.contains(cls) else { return }
    await signedWrite(op: "calendar.classify", leaves: [leaf("changes", "calendar.classify", "calendar:\(id)", ["calendar": .text(id), "class": .text(cls)])],
                      path: "api/v1/circles/changes", target: "calendar:\(id)", reason: word("save"))
    await loadSettings()
  }

  /// "Pause all answers" (stopAll): a narrowing, posted on the direct path too.
  public func stopAll() async {
    await signedWrite(op: "stop.all", leaves: [leaf("release", "stop.all", "stop", ["on": true])], path: "api/v1/circles/changes", kind: .narrow,
                      target: "stop", reason: word("save"), narrowing: true)
  }

  /// What a lift has to name so that nothing is stopped any more: every stop the chain holds, and every one only the asker
  /// page has, by its leaf. One of this device's still on its way to the server is none of them yet: lifted now, it would
  /// stop everything again when it arrives.
  var stopsToLift: [String] {
    let standing = ledger.standingStops
    guard !narrowings.stops.isEmpty, !narrowings.items.contains(where: { $0.op == "stop.all" && $0.gateway == .waiting }) else { return standing }
    let recorded = Set(ledger.records("release", op: "stop.all").compactMap { try? Bytes.hex(Envelope.leafHash($0.leaf)) })
    let lifted = Set(ledger.records("release", op: "lift.stop").compactMap { $0.body["stop"]?.string })
    return standing + narrowings.stops.filter { !recorded.contains($0) && !lifted.contains($0) }
  }

  /// Whether a Stop all holds: no answer goes out, his own or an automatic one, until "Resume answers".
  public var stopped: Bool { !stopsToLift.isEmpty }

  /// "Resume answers" (liftStop): every stop that holds is lifted in one envelope, under one confirmation, over the log as it is now.
  /// Sent at once or not at all: a lift that waited in the outbox would open what he thinks is stopped.
  public func liftStops() async {
    await loadLogs()
    let obj = "stop", first = ledger.version("release", obj)
    let leaves = stopsToLift.enumerated().map { i, s in
      Envelope.changeLeaf(chain: "release", op: "lift.stop", obj: obj, baseVersion: first + i, body: ["stop": .text(s)])
    }
    guard !leaves.isEmpty else { return }
    await signedWrite(op: "lift.stop", leaves: leaves, path: "api/v1/circles/changes", target: obj, reason: word("liftStop"), queueOffline: false)
    if !stopped { narrowings.stopsLifted() }
    await loadAsks()
  }

  // MARK: contours on the release path (phase 1's edits, signed)

  /// `contours.set`: every contour with its flags, signed at the genesis and after every contour change.
  public func signContours(_ list: [(id: String, version: Int, neverOut: Bool, quotableOk: Bool, separate: Bool)]) async {
    await signedWrite(op: "contours.set", leaves: [contoursLeaf(list)], path: "api/v1/circles/changes", target: "contours", reason: word("save"))
  }

  func contoursLeaf(_ list: [(id: String, version: Int, neverOut: Bool, quotableOk: Bool, separate: Bool)]) -> Value {
    let body: Value = ["contours": .array(list.map {
      ["id": .text($0.id), "version": .int(Int64($0.version)), "never_out": .bool($0.neverOut), "quotable_ok": .bool($0.quotableOk),
       "separate_storage": .bool($0.separate), "deleted": false]
    })]
    return leaf("release", "contours.set", "contours", body)
  }

  /// A statement's receivers (`statement.mark`), bound to the salted content hash of its text.
  public func markStatement(_ id: String, text: String, contours: [String], circles: [String], people: [String]) async {
    let row = ContentRow(text)
    let body: Value = ["sha": .text(row.hash), "contours": .array(contours.map { .text($0) }),
                       "receivers": ["circles": .array(circles.map { .text($0) }), "people": .array(people.map { .text($0) })]]
    await signedWrite(op: "statement.mark", leaves: [leaf("release", "statement.mark", "statement:\(id)", body)], path: "api/v1/circles/changes",
                      extra: Self.content([row]), target: "statement:\(id)", reason: circles.compactMap { circleName($0) }.joined(separator: ", "))
  }

  /// A fact he read and marked quotable (`quote.mark`), bound to the hash of the text he saw.
  public func markQuote(edge: String, text: String, contours: [String], circles: [String], people: [String]) async {
    let key = edge.hasPrefix("edge:") ? edge : "edge:\(edge)"
    let body: Value = ["key": .text(key), "sha256": .text(Bytes.hex(Bytes.sha256(Data(text.utf8)))), "contours": .array(contours.map { .text($0) }),
                       "receivers": ["circles": .array(circles.map { .text($0) }), "people": .array(people.map { .text($0) })]]
    await signedWrite(op: "quote.mark", leaves: [leaf("release", "quote.mark", "quote:\(key)", body)], path: "api/v1/circles/changes", target: key,
                      reason: circles.compactMap { circleName($0) }.joined(separator: ", "))
  }

  // MARK: approvers

  /// Removes an approving device (any approver but the recovery one): a narrowing, direct path too. [seen]: the devices on
  /// the page he tapped; any other that stays is named before he confirms.
  public func removeApprover(_ key: String, seen: Set<String>? = nil) async {
    let body: Value = ["key": .text(key)], seen = seen ?? Set(approverKeys)
    await agreeKeys(for: "approver.revoke", body: body)
    await signedKeyChange("approver.revoke", obj: "approver:\(key)", body: body, method: "DELETE", path: "api/v1/approvers/\(key)", kind: .narrow,
                          target: key, reason: "\(word("removeDevice")): \(ledger.approverName(key) ?? local("card.unverified_name"))", narrowing: true, seen: seen)
    await loadSettings()
  }

  /// This device adds another one, whose keys it checked under that device's own secret (takePending):
  /// `approver.add` with every audit key wrapped to the new device.
  public func addApprover(pub: String, agreementPub: String, name: String) async -> Bool {
    guard let key = try? Keys.keyID(pub), let sha = DeviceKeys.sha(agreementPub), !device.auditSeeds().isEmpty else { return false }
    // the chain takes a key once: one it has already (the answer, or the pins, were lost on the way) only needs its pins
    await loadLogs()
    if pinned, let st = ledger.state, st.keyValid(key), st.approvers[key]?.agreeSHA == sha { return true }
    adding = [sha: agreementPub]
    defer { adding = [:] }
    let row = ContentRow(name)
    let v = await signedKeyChange("approver.add", obj: "approver:\(key)",
                                  body: ["key": .text(key), "pub": .text(pub), "kind": "hardware", "agree_sha256": .text(sha)], path: "api/v1/approvers",
                                  extra: Self.content([row]).merging(["agree_pub": .text(agreementPub)]) { a, _ in a },
                                  beside: [leaf("changes", "approver.name", "approver:\(key)", ["key": .text(key), "name_sha": .text(row.hash)])],
                                  target: key, reason: word("addDevice"))
    if v != nil { rememberAgree([agreementPub]) }
    await loadSettings()
    return v != nil
  }

  /// The QR a new device shows (PROTOCOL.md §14, as Android writes it): the one-time secret as its typed code behind a
  /// prefix. The keys themselves wait at the relay under that secret's mac, and the pins come back under it, so the
  /// secret never reaches the server and scanning does exactly what typing does.
  nonisolated public static let deviceQRPrefix = "suslik-approver:v1:"
  nonisolated public static func deviceQR(code: String) -> String { deviceQRPrefix + code }

  /// The new device's secret, from its QR or its typed code.
  nonisolated static func deviceSecret(_ text: String) -> Data? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return try? TypedCode.decode(t.hasPrefix(deviceQRPrefix) ? String(t.dropFirst(deviceQRPrefix.count)) : t)
  }
}

// MARK: - the rest of Settings ▸ Circles

extension CirclesModel {
  /// "Re-invite everyone" (a changed address, a reset): a new invite per person, one leaf each, one confirmation;
  /// the links are kept on this device to show and send. Needs the server.
  public func reinviteAll() async {
    guard let host = askerHost, let fp = ledger.state?.fingerprint else { notice = Notice(text: needsServer, bad: true); return }
    let people = (askersAnswer?["people"]?.array ?? []).compactMap { $0["id"]?.string }
    var leaves: [Value] = []
    var links: [String: URL] = [:]
    for p in people {
      let asker = askerID(for: p), token = Bytes.random(16)
      leaves.append(leaf("askers", "asker.invite", asker, ["asker": .text(asker), "person": .text(p), "token_sha256": .text(Bytes.hex(Bytes.sha256(token))),
                                                           "expires_at": .int(now() + 7 * 86_400_000), "fingerprint": .text(fp)]))
      links[asker] = Self.inviteLink(host: host, asker: asker, token: token, fingerprint: fp).map { Self.named($0, inviteName) }
    }
    guard !leaves.isEmpty else { return }
    if await signedWrite(op: "asker.invite", leaves: leaves, path: "api/v1/askers/reinvite-all", target: "reinvite", reason: word("reinviteAll"),
                         queueOffline: false) != nil {
      invites.merge(links) { $1 }
    }
    await loadAskers()
  }

  /// One line of a person's history: what they asked, or what went back.
  public struct HistoryLine: Identifiable, Equatable, Sendable {
    public let id: Int
    public let at: Int64
    public let asked: Bool
    public let text: String
  }

  /// A person's past questions and answers, newest first: desk-core's audit rows, each `{question}`, `{do, body}` (his
  /// answer) or `{auto}` (an automatic one), sealed to the audit key (purpose `audit`) and opened here. A row with no
  /// words in it (a card signed, a device registered) says nothing to him and is not listed.
  public func history(_ person: String) async -> [HistoryLine] {
    let seeds = device.auditSeeds()
    guard !seeds.isEmpty, let v = try? await get("api/v1/circles/people/\(person)/asks") else { return [] }
    learn(v)
    return (v["items"]?.array ?? []).enumerated().compactMap { i, x in
      guard let s = x["sealed"]?.string, let d = try? Seal.open(seeds: seeds, purpose: "audit", s), let o = try? DCBOR.decode(d) else { return nil }
      let at = x["at"]?.int ?? 0
      if let q = o["question"]?.string { return HistoryLine(id: i, at: at, asked: true, text: q) }
      return (o["body"]?.string ?? o["auto"]?.string).map { HistoryLine(id: i, at: at, asked: false, text: $0) }
    }
  }

  /// A trip added by hand (Settings ▸ Circles ▸ Trips): his own dates, country and city as a salted content row,
  /// with the contours it may come from.
  public func addTrip(from: String, to: String, country: String, city: String, contours: [String]) async {
    let id = CircleID.make("tr_")
    let text = Value.object(["from": .text(from), "to": .text(to), "country": .text(country), "city": .text(city)]).json
    let row = ContentRow(text)
    await signedWrite(op: "trip.confirm", leaves: [leaf("release", "trip.confirm", "trip:\(id)", ["trip": .text(id), "sha": .text(row.hash),
                                                                                                    "contours": .array(contours.map { .text($0) }), "deleted": false])],
                      path: "api/v1/circles/changes", extra: Self.content([row]), target: id, reason: word("trips"))
    await loadSettings()
  }

  /// "New recovery code" (spec §8.2), made on this device and not sent yet: the current code opened the blob; a new code,
  /// recovery approver, recovery key, audit key and blob are made. He reads the code and types it back before anything
  /// goes out (rotate), so that no lost answer can leave the chain with a code nobody has.
  public struct NewRecovery: Sendable {
    public let code: String
    let typed: Data
    let oldKey: SoftwareSigner
    let newKey: String
    let auditSeed: Data
    let held: [Data]
    let body: Value
    let blob: String
    /// The approving devices he has seen; one that came in since is named before this is signed (`Rotated.came`).
    public var seen: Set<String>
  }

  /// → nil when the current code is not the one in force, or the server is away (the notice says why).
  public func newRecovery(current typed: String) async -> NewRecovery? {
    guard pinned, let state = ledger.state else { notice = Notice(text: local("banner.not_approver"), bad: true); return nil }
    let seen = Set(approverKeys)
    guard let code = try? TypedCode.decode(typed) else { notice = Notice(text: local("genesis.mismatch"), bad: true); return nil }
    guard let v = try? await get("api/v1/approvers/recovery") else { notice = Notice(text: needsServer, bad: true); return nil }
    guard let blobBytes = v["blob"]?.string.flatMap({ try? Bytes.unb64u($0) }), let blob = try? DCBOR.decode(blobBytes),
      let (contents, old) = try? Recovery.openBlob(blob, code: code), let oldKey = try? SoftwareSigner(scalarHex: contents.recoveryApprover)
    else { notice = Notice(text: local("genesis.mismatch"), bad: true); return nil }
    let newCode = Bytes.random(16), newApprover = SoftwareSigner(), auditSeed = Bytes.random(32), salt = Bytes.random(16)
    let from = await recoverySeeds(contents, old, in: state)
    let held = from + device.auditSeeds().filter { !from.contains($0) }
    // the new blob pins the genesis this device holds (an older blob without the third pin is replaced by one with it)
    guard let derived = try? Recovery.derive(code: newCode, salt: salt), let pins = try? Recovery.pins(genesis: state.genesis, recoveryPub: derived.recoveryPub),
      let (newBlob, _) = try? Recovery.makeBlob(code: newCode, contents: .init(recoveryApprover: newApprover.scalarHex,
                                                                                auditSeeds: (DeviceKeys.ofChain(held, state) + [auditSeed]).map(Bytes.hex),
                                                                                pins: pins),
                                                salt: salt),
      let newBytes = try? DCBOR.encode(newBlob), let shown = try? TypedCode.encode(newCode)
    else { return nil }
    return NewRecovery(code: shown, typed: newCode, oldKey: oldKey, newKey: newApprover.keyID, auditSeed: auditSeed, held: held,
                       body: ["new": ["key": .text(newApprover.keyID), "pub": .text(newApprover.pub)], "recovery_pub": .text(derived.recoveryPub),
                              "blob_sha256": .text(Bytes.hex(Bytes.sha256(newBytes)))], blob: Bytes.b64u(newBytes), seen: seen)
  }

  /// What became of a rotation: in the chain; the code typed back is another; devices he has not seen would get the new
  /// audit key, so nothing was signed for them yet; no answer came, so it may be there or not; refused, for good.
  public enum Rotated: Equatable, Sendable { case done, differs, came(Set<String>), unknown(String), refused(String) }

  /// Signs and sends [n] with the old recovery approver (`recovery.rotate`), once he typed its code back as [back]: it
  /// takes effect after 24 hours unless cancelled. With no answer the chain is asked whether it holds the rotation, and
  /// the same [n] may be sent again; until one of the two is known, its code stays the one to keep.
  public func rotate(_ n: NewRecovery, typedBack back: String) async -> Rotated {
    guard (try? TypedCode.decode(back)) == n.typed else { return .differs }
    // a try before this one may have landed without its answer
    await loadLogs()
    if rotated(n) { return .done }
    func came() -> Set<String> { cameIn("recovery.rotate", body: n.body, signer: n.oldKey.keyID, seen: n.seen) }
    guard came().isEmpty else { return .came(came()) }
    await agreeKeys(for: "recovery.rotate", body: n.body, signer: n.oldKey.keyID)
    var left: [String] = []
    var outcome = await post(n, &left)
    // wrapped for other devices than the chain holds now, or signed at older heads: made again once
    if outcome.staleWraps {
      await loadLogs()
      // only the heads this device verified itself are ever signed against
      if case .heads(let t, let heads) = outcome, heads.isEmpty || heads != ledger.heads { return .refused(t) }
      await readAuditKeys(again: true)
      guard came().isEmpty else { return .came(came()) }
      outcome = await post(n, &left)
    }
    await loadLogs()
    if !rotated(n) {
      switch outcome {
      case .done, .later: return .unknown(needsServer)
      case .again(let t, _), .refused(let t, _), .clock(let t, _), .heads(let t, _): return .refused(t)
      }
    }
    if let line = leftLine(left) { notice = Notice(text: line, bad: true) }
    await loadSettings()
    return .done
  }

  private func rotated(_ n: NewRecovery) -> Bool { ledger.state?.rotations.contains { $0.newKey == n.newKey } == true }

  private func post(_ n: NewRecovery, _ left: inout [String]) async -> SignedOutcome {
    do {
      // an audit key that came since the code was made (another device's removal) is given to the new recovery key too
      let held = n.held + device.auditSeeds().filter { !n.held.contains($0) }
      let c = try keyChange("recovery.rotate", obj: "recovery", body: n.body, signer: n.oldKey.keyID, held: held, new: n.auditSeed)
      left = c.left
      let (s, _) = try await sign(op: "recovery.rotate", leaves: c.leaves, reason: "", signer: n.oldKey)
      let wire = (s.wire.object ?? [:]).merging(c.extra) { a, _ in a }.merging(["blob": .text(n.blob)]) { a, _ in a }
      return .done(try await backend.sectionsData("POST", "api/v1/approvers/recovery/rotate", query: [], body: Value.object(wire).jsonData))
    } catch let e as GatewayError {
      return SignedQueue.outcome(e)
    } catch {
      return .refused(PlainReason.of(error), code: nil)
    }
  }

  /// The removal of [key] with the recovery code that this device may still stop, as the record that names it; nil: none.
  public func stoppableRemoval(_ key: String) -> Int? {
    guard canApprove, let st = ledger.state, let me = device.keyID else { return nil }
    return Chains.cancellableRemoval(st, of: key, by: me, now: now())
  }

  /// Keeps a device someone with the recovery code is removing: it signs again, and gets the audit keys it missed.
  public func keepApprover(_ key: String) async {
    guard let seq = stoppableRemoval(key) else { return }
    let body: Value = ["seq": .int(Int64(seq))]
    await agreeKeys(for: "recovery.cancel", body: body)
    await signedKeyChange("recovery.cancel", obj: "recovery", body: body, path: "api/v1/approvers/recovery/cancel", target: "recovery",
                          reason: "\(word("keepDevice")): \(ledger.approverName(key) ?? local("card.unverified_name"))", seen: Set(approverKeys))
    await loadSettings()
  }

  /// Cancels a pending rotation he did not make (any hardware approver): with a new audit key, so that the code it took
  /// back opens nothing sealed afterwards.
  public func cancelRotation(seq: Int, seen: Set<String>? = nil) async {
    let body: Value = ["seq": .int(Int64(seq))], seen = seen ?? Set(approverKeys)
    await agreeKeys(for: "recovery.cancel", body: body)
    await signedKeyChange("recovery.cancel", obj: "recovery", body: body, path: "api/v1/approvers/recovery/cancel", target: "recovery",
                          reason: word("cancelRotation"), seen: seen)
    await loadSettings()
  }
}
