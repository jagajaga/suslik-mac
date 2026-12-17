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

  /// A new circle: its name (changes), its policy (release) and its members, one Save, one confirmation.
  @discardableResult
  public func createCircle(name: String, urgent: Bool, policy: CirclesLedger.Policy, members: [String]) async -> String? {
    let id = CircleID.make("tc_")
    let row = ContentRow(name)
    var leaves = [leaf("changes", "circle.name", "circle:\(id)", ["circle": .text(id), "name_sha": .text(row.hash), "urgent": .bool(urgent)]),
                  leaf("release", "policy.set", "policy:\(id)", policyBody(id, policy))]
    if !members.isEmpty { leaves.append(leaf("release", "circle.members", "members:\(id)", ["circle": .text(id), "people": .array(members.map { .text($0) })])) }
    let v = await signedWrite(op: Self.op(leaves), leaves: leaves, path: "api/v1/trust-circles", extra: Self.content([row]), target: id, reason: word("save"))
    await loadCircles()
    return v == nil && queue.isPending(id) == false ? nil : id
  }

  func policyBody(_ id: String, _ p: CirclesLedger.Policy) -> Value {
    var b = p.value.object ?? [:]
    b["circle"] = .text(id)
    b["intents"] = .object(p.intents.filter { $0.value != "none" }.mapValues { .text($0) })
    return .object(b)
  }

  /// A circle's Save: whichever of its name, policy and members changed, in one envelope.
  public func saveCircle(_ id: String, name: String?, urgent: Bool?, policy: CirclesLedger.Policy?, members: [String]?) async {
    var leaves: [Value] = []
    var rows: [ContentRow] = []
    if name != nil || urgent != nil {
      let row = ContentRow(name ?? ledger.circleName(id) ?? "")
      rows.append(row)
      leaves.append(leaf("changes", "circle.name", "circle:\(id)", ["circle": .text(id), "name_sha": .text(row.hash),
                                                                      "urgent": .bool(urgent ?? ledger.circleUrgent(id))]))
    }
    if let policy { leaves.append(leaf("release", "policy.set", "policy:\(id)", policyBody(id, policy))) }
    if let members { leaves.append(leaf("release", "circle.members", "members:\(id)", ["circle": .text(id), "people": .array(members.map { .text($0) })])) }
    guard !leaves.isEmpty else { return }
    let path = members != nil && name == nil && policy == nil ? "api/v1/trust-circles/\(id)/members" : "api/v1/trust-circles/\(id)"
    await signedWrite(op: Self.op(leaves), leaves: leaves, method: path.hasSuffix("/members") ? "PUT" : "PATCH", path: path,
                      extra: Self.content(rows), target: id, reason: word("save"))
    await loadCircles()
  }

  public func deleteCircle(_ id: String) async {
    await signedWrite(op: "circle.delete", leaves: [leaf("release", "circle.delete", "circle:\(id)", ["circle": .text(id)])], method: "DELETE",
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
    let body: Value = ["person": .text(w.person), "intent": w.intent.map(Value.text) ?? .null, "contour": w.contour.map(Value.text) ?? .null,
                       "precision": w.precision.map(Value.text) ?? .null, "from_ask": .null, "once": false, "void": true]
    await signedWrite(op: "policy.widen", leaves: [leaf("release", "policy.widen", w.obj, body)], path: "api/v1/circles/changes", target: w.obj,
                      reason: word("save"))
  }

  // MARK: people who can ask (spec §9.1)

  /// "Invite someone new": a person in the front desk's own records, with the name he typed, in [circle] (or none).
  @discardableResult
  public func newPerson(name: String, circle: String?) async -> String? {
    let id = CircleID.make("pe_")
    let row = ContentRow(name)
    var leaves = [leaf("changes", "person.name", "person:\(id)", ["person": .text(id), "name_sha": .text(row.hash)])]
    if let circle {
      let people = ledger.members(circle) + [id]
      leaves.append(leaf("release", "circle.members", "members:\(circle)", ["circle": .text(circle), "people": .array(people.map { .text($0) })]))
    }
    let v = await signedWrite(op: Self.op(leaves), leaves: leaves, path: "api/v1/circles/people", extra: Self.content([row]), target: id, reason: word("save"))
    await loadAskers()
    return v != nil || queue.isPending(id) ? id : nil
  }

  /// A person moved to [circle] (nil: no circle): one `circle.members` leaf for the circle they join, and one for the
  /// circle they leave.
  public func move(_ person: String, to circle: String?) async {
    var leaves: [Value] = []
    if let from = ledger.circle(of: person), from != circle {
      leaves.append(leaf("release", "circle.members", "members:\(from)", ["circle": .text(from), "people": .array(ledger.members(from).filter { $0 != person }.map { .text($0) })]))
    }
    if let circle, !ledger.members(circle).contains(person) {
      leaves.append(leaf("release", "circle.members", "members:\(circle)", ["circle": .text(circle), "people": .array((ledger.members(circle) + [person]).map { .text($0) })]))
    }
    guard !leaves.isEmpty else { return }
    await signedWrite(op: "circle.members", leaves: leaves, path: "api/v1/circles/changes", target: person, reason: word("save"))
    await loadAskers()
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
    await signedWrite(op: Self.op(leaves), leaves: leaves, path: "api/v1/askers/\(asker)/nonce", target: asker, reason: word("confirmDevice"))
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

  /// "Stop all release": a narrowing, posted on the direct path too.
  public func stopAll() async {
    await signedWrite(op: "stop.all", leaves: [leaf("release", "stop.all", "stop", ["on": true])], path: "api/v1/circles/changes", kind: .narrow,
                      target: "stop", reason: word("save"), narrowing: true)
  }

  // MARK: contours on the release path (phase 1's edits, signed)

  /// `contours.set`: every contour with its flags, signed at the genesis and after every contour change.
  public func signContours(_ list: [(id: String, version: Int, neverOut: Bool, quotableOk: Bool, separate: Bool)]) async {
    let body: Value = ["contours": .array(list.map {
      ["id": .text($0.id), "version": .int(Int64($0.version)), "never_out": .bool($0.neverOut), "quotable_ok": .bool($0.quotableOk),
       "separate_storage": .bool($0.separate), "deleted": false]
    })]
    await signedWrite(op: "contours.set", leaves: [leaf("release", "contours.set", "contours", body)], path: "api/v1/circles/changes",
                      target: "contours", reason: word("save"))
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

  /// Removes an approving device (any approver but the recovery one): a narrowing, direct path too.
  public func removeApprover(_ key: String) async {
    await signedWrite(op: "approver.revoke", leaves: [leaf("approvers", "approver.revoke", "approver:\(key)", ["key": .text(key)])], method: "DELETE",
                      path: "api/v1/approvers/\(key)", kind: .narrow, target: key, reason: word("removeDevice"), narrowing: true)
    await loadSettings()
  }

  /// This device adds another one, whose keys it checked under that device's own secret (takePending):
  /// `approver.add` with the audit key sealed to the new device.
  public func addApprover(pub: String, agreementPub: String, name: String) async -> Bool {
    guard let key = try? Keys.keyID(pub), let seed = device.auditSeed(), let wrap = try? ApproverDevice.wrapAudit(seeds: [seed], to: agreementPub) else {
      return false
    }
    let row = ContentRow(name)
    let leaves = [leaf("approvers", "approver.add", "approver:\(key)", ["key": .text(key), "pub": .text(pub), "kind": "hardware", "audit_wrap": .text(wrap)]),
                  leaf("changes", "approver.name", "approver:\(key)", ["key": .text(key), "name_sha": .text(row.hash)])]
    let v = await signedWrite(op: "approver.add", leaves: leaves, path: "api/v1/approvers", extra: Self.content([row]), target: key, reason: word("addDevice"),
                              queueOffline: false)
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
    guard let seed = device.auditSeed(), let v = try? await get("api/v1/circles/people/\(person)/asks") else { return [] }
    learn(v)
    return (v["items"]?.array ?? []).enumerated().compactMap { i, x in
      guard let s = x["sealed"]?.string, let d = try? Seal.open(seed: seed, purpose: "audit", s), let o = try? DCBOR.decode(d) else { return nil }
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

  /// "New recovery code" (spec §8.2): the current code opens the blob; a new code, recovery approver, recovery key,
  /// audit key and blob are made; the old recovery approver signs `recovery.rotate`, which takes effect after 24 hours
  /// unless cancelled. → the new code to show once, or nil (the notice says why).
  public func rotateRecovery(current typed: String) async -> String? {
    guard pinned else { notice = Notice(text: local("banner.not_approver"), bad: true); return nil }
    guard let code = try? TypedCode.decode(typed), let v = try? await get("api/v1/approvers/recovery"),
      let blobBytes = v["blob"]?.string.flatMap({ try? Bytes.unb64u($0) }), let blob = try? DCBOR.decode(blobBytes),
      let (contents, _) = try? Recovery.openBlob(blob, code: code), let oldKey = try? SoftwareSigner(scalarHex: contents.recoveryApprover)
    else { notice = Notice(text: local("genesis.mismatch"), bad: true); return nil }
    let newCode = Bytes.random(16), newApprover = SoftwareSigner(), auditSeed = Bytes.random(32), salt = Bytes.random(16)
    // the new blob pins the genesis this device holds (an older blob without the third pin is replaced by one with it)
    guard let derived = try? Recovery.derive(code: newCode, salt: salt),
      let pins = ledger.state.flatMap({ try? Recovery.pins(genesis: $0.genesis, recoveryPub: derived.recoveryPub) }),
      let (newBlob, _) = try? Recovery.makeBlob(code: newCode, contents: .init(recoveryApprover: newApprover.scalarHex,
                                                                                auditSeeds: contents.auditSeeds + [Bytes.hex(auditSeed)],
                                                                                pins: pins),
                                                salt: salt),
      let newBytes = try? DCBOR.encode(newBlob), let auditPub = try? Seal.publicKey(seed: auditSeed)
    else { return nil }
    let body: Value = ["new": ["key": .text(newApprover.keyID), "pub": .text(newApprover.pub)], "recovery_pub": .text(derived.recoveryPub),
                       "audit_pub": .text(auditPub), "blob_sha256": .text(Bytes.hex(Bytes.sha256(newBytes)))]
    let l = leaf("approvers", "recovery.rotate", "recovery", body)
    do {
      let (s, _) = try await sign(op: "recovery.rotate", leaves: [l], reason: "", signer: oldKey)
      var wire = s.wire.object ?? [:]
      wire["blob"] = .text(Bytes.b64u(newBytes))
      _ = try await backend.sectionsData("POST", "api/v1/approvers/recovery/rotate", query: [], body: Value.object(wire).jsonData)
    } catch {
      notice = Notice(text: PlainReason.of(error), bad: true)
      return nil
    }
    try? device.keepAudit(seed: auditSeed)
    await loadLogs()
    await loadSettings()
    return try? TypedCode.encode(newCode)
  }

  /// Cancels a pending rotation he did not make (any hardware approver).
  public func cancelRotation(seq: Int) async {
    await signedWrite(op: "recovery.cancel", leaves: [leaf("approvers", "recovery.cancel", "recovery", ["seq": .int(Int64(seq))])],
                      path: "api/v1/approvers/recovery/cancel", target: "recovery", reason: word("cancelRotation"))
    await loadSettings()
  }
}
