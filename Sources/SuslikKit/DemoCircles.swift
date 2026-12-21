import CirclesCore
import CryptoKit
import Foundation

extension DemoBackend {
  /// The code that opens the recovery blob of a demo started with `-circles-recoverable` (the captures type it).
  public static var circlesRecoveryCode: String? {
    guard ProcessInfo.processInfo.arguments.contains(where: { $0.hasSuffix("-circles-recoverable") }) else { return nil }
    return try? TypedCode.encode(DemoCircles.recoveryCode)
  }
}

/// The demo's circles: desk-core and its owner routes in memory (docs/API.md "Circles: asks, approval, circles,
/// askers"), with an invented owner, invented people and their invented questions. It signs what the real components
/// sign (cards by desk-core, parses by desk-llm-proxy, flags by the day signer, receipts by desk-gate, marks), keeps
/// real chains from a genesis whose device key is the demo device's (ApproverDevice.demoScalar), and appends every
/// change leaf the app signs, so the app verifies the demo exactly as it verifies a server.
struct DemoCircles: Sendable {
  struct Person: Sendable { var id: String; var name: String; var asker: String; var cred: P256.Signing.PrivateKey; var confirmed: Bool }

  var genesis = Data()
  var records: [String: [Data]] = Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, []) })
  var content: [String: Data] = [:]
  var keys: [String: P256.Signing.PrivateKey] = [:]
  var people: [Person] = []
  var cards: [Value] = []
  var dismissed: Set<String> = []
  /// Asks he declined, and when: desk-core keeps an invite link's card 15 minutes, declined, for "Tell {person} no".
  var declinedAt: [String: Int64] = [:]
  var decided: [String: String] = [:]
  var ctr: Int64 = 0
  var checks: [String: String] = [:]
  var day: Date = Date()
  /// People whose suspension was lifted: desk-core drafts their held cards again (PROTOCOL.md §8.4).
  var lifted: Set<String> = []
  /// (Tests) digest questions of kinds no server builds, signed and sealed as the day signer would: the app shows none.
  var unbuiltKinds: [String] = []
  /// (Tests) GET /v1/approvers' approvers ({key, state, provisional_until}) and waiting recovery revocations.
  var approverStates: [Value] = []
  var revocations: [Value] = []
  /// The pairing relay (core_routes pending/pins): each entry is read once.
  var pendingApprover: Value = .null
  var pendingPins: Value = .null
  /// (Tests) the recovery blob whose code is `recoveryCode`, when the demo was made with one: deriving it takes a second.
  var recoveryBlob: Data?
  static let recoveryCode = Data(repeating: 0x3C, count: 16)
  /// Asks whose own text the draft check held, not yet confirmed: desk-core holds the card as check_held (§8.4).
  var checkHeld: Set<String> = []

  static let deviceScalar = ApproverDevice.demoScalar
  static let auditSeed = ApproverDevice.demoAuditSeed
  static let host = "ask.alex-example.net"
  /// The audit key everything is sealed to: the genesis's, then each new one's as it takes effect.
  var auditPub = try! Seal.publicKey(seed: ApproverDevice.demoAuditSeed)
  /// The `devices/` folder: key-agreement keys and wraps by hash. (Tests) take one out to lose that file.
  var deviceFiles: [String: Value] = [:]

  /// The owner's language (desk-core's owner_lang): desk-core's words, his circle names and the day signer's questions
  /// are in it. The device's by default, as the app-local words are; a test may make a demo in another.
  let lang: String

  /// What the Memory page calls each contour, in its order (`unsigned_name`), as the demo's page has them now.
  var memoryNames: [(id: String, name: String)]
  /// Whether the contours and their names were signed before (all but Work's); `-circles-names` starts as at the first
  /// set-up, with all of them waiting for his "Confirm all names".
  let namesSigned: Bool
  /// Whether his name and his home zone were signed before; `-circles-needs` starts without them, as one who set circles
  /// up before the app asked for them.
  let needsSigned: Bool
  /// Parts of the server that have not read his changes (`-circles-behind`): the asker page's mark lacks one, so an answer
  /// he sent waits for it, and the calendar signer lost its place and waits for his signature.
  let behind: Bool

  /// One thing gone differently on the server, for the pictures of what the apps say then: the demo started with
  /// `-circles-warned`, and so on.
  enum Case: String, CaseIterable, Sendable {
    /// One calendar can't be read now: the day signer warns on every answer.
    case warned
    /// The days of two answers are still being checked: one never was, the other's check ran out.
    case unchecked
    /// The first ask is drawn again while he writes his own answer to it, and one over the older card comes back.
    case redraws
    /// The front desk isn't running.
    case deskDown = "desk-down"
    /// Someone with his recovery code is removing his iPhone: it waits, and this device may stop it.
    case removal
    /// Suslik is still writing one answer, and could not write another (the Claude allowance is paused).
    case drafting
    /// Work and Close friends answer availability by themselves: Dana's dinner answer goes tomorrow morning, Marco's at
    /// the next digest, unless he answers first (suslik#270).
    case automatic
    /// He declined Dana's dinner question just now: the card says so, with "Tell Dana no" (suslik#250).
    case declined
    static var started: Case? { allCases.first { DemoCircles.started(with: "-circles-\($0.rawValue)") } }
  }
  let shows: Case?
  /// The asks drawn again since the demo began (`Case.redraws`).
  var redrawn: Set<String> = []

  static func started(with flag: String) -> Bool { ProcessInfo.processInfo.arguments.contains { $0.hasSuffix(flag) } }

  init(lang: String = DemoCircles.deviceLang, recoverable: Bool = false, namesSigned: Bool = !DemoCircles.started(with: "-circles-names"),
       needsSigned: Bool = !DemoCircles.started(with: "-circles-needs"), behind: Bool = DemoCircles.started(with: "-circles-behind"),
       shows: Case? = Case.started) {
    self.shows = shows
    self.lang = lang
    self.namesSigned = namesSigned
    self.needsSigned = needsSigned
    self.behind = behind
    memoryNames = DemoContours.starter.map { ($0.id, DemoContours.starterNames[lang]?[$0.id]?.name ?? $0.name) }
    build(now: Date(), recoverable: recoverable || DemoBackend.circlesRecoveryCode != nil)
  }

  /// His circles' names: owner-written (spec §6.2), so in his language, never a starter default.
  var circleNames: [String: String] {
    lang == "ru" ? ["tc_CLOSEAAA": "Близкие друзья", "tc_WORKAAAA": "Работа"] : ["tc_CLOSEAAA": "Close friends", "tc_WORKAAAA": "Work"]
  }

  // MARK: building the demo's state

  mutating func build(now: Date, recoverable: Bool = false) {
    day = now
    for c in ["desk-core", "desk-gate", "desk-export", "day-signer", "desk-llm-proxy", "draft-check"] { keys[c] = P256.Signing.PrivateKey() }
    let device = try! SoftwareSigner(scalarHex: Self.deviceScalar)
    let recovery = SoftwareSigner()
    // a phone added with the recovery code two days ago: provisional for another 52 hours (GET /v1/approvers)
    let phone = SoftwareSigner()
    let agree = [try! Seal.publicKey(seed: ApproverDevice.demoAgreeSeed), try! Seal.publicKey(seed: Data(repeating: 0x5C, count: 32))]
    for a in agree { deviceFiles[DeviceKeys.sha(a)!] = .text(a) }
    let salt = Bytes.random(16)
    let recoveryPub = recoverable ? try! Recovery.derive(code: Self.recoveryCode, salt: salt).recoveryPub
      : try! Seal.publicKey(seed: Data(repeating: 7, count: 32))
    var g: Value = [
      "v": 1,
      "approvers": [["key": .text(device.keyID), "pub": .text(device.pub), "kind": "hardware", "agree_sha256": .text(DeviceKeys.sha(agree[0])!)],
                    ["key": .text(phone.keyID), "pub": .text(phone.pub), "kind": "hardware", "agree_sha256": .text(DeviceKeys.sha(agree[1])!)],
                    ["key": .text(recovery.keyID), "pub": .text(recovery.pub), "kind": "recovery"]],
      "audit_pub": .text(auditPub), "recovery_pub": .text(recoveryPub),
      "components": .object(keys.mapValues { .text(Keys.pub($0.publicKey)) }), "blob_sha256": .text(String(repeating: "e5", count: 32)),
      "ts": .int(Int64(now.timeIntervalSince1970 * 1000) - 30 * 86_400_000), "salt": .text(Bytes.salt()), "hmac": "",
    ]
    if recoverable {
      let (blob, _) = try! Recovery.makeBlob(code: Self.recoveryCode, contents: .init(
        recoveryApprover: recovery.scalarHex, auditSeeds: [Bytes.hex(Self.auditSeed)], pins: Recovery.pins(genesis: g, recoveryPub: recoveryPub)), salt: salt)
      recoveryBlob = try! DCBOR.encode(blob)
      g = g.setting("blob_sha256", .text(Bytes.hex(Bytes.sha256(recoveryBlob!))))
    }
    genesis = try! DCBOR.encode(g)
    // the owner's records, signed by the demo device
    people = [("pe_DANAAAAA", "Dana Whitfield", "as_DANAAAAA", true), ("pe_MARCOAAA", "Marco Rossi", "as_MARCOAAA", true),
              ("pe_PRIYAAAA", "Priya Nair", "as_PRIYAAAA", false), ("pe_SAMOAAAA", "Sam Okafor", "as_SAMOAAAA", true),
              ("pe_NOORAAAA", "Noor Haddad", "as_NOORAAAA", true)].map { Person(id: $0.0, name: $0.1, asker: $0.2, cred: P256.Signing.PrivateKey(), confirmed: $0.3) }
    var leaves: [Value] = []
    if needsSigned {
      leaves.append(change("release", "owner.name", "owner.name", ["name": "Alex", "lang": .text(lang)]))
      leaves.append(change("changes", "home.set", "home", ["sha": .text(row(CirclesHome(tz: "Europe/Berlin").text))]))
    }
    let deviceName = row("Alex's MacBook Air")
    leaves.append(change("changes", "approver.name", "approver:\(device.keyID)", ["key": .text(device.keyID), "name_sha": .text(deviceName)]))
    let phoneName = row("Alex's iPhone")
    leaves.append(change("changes", "approver.name", "approver:\(phone.keyID)", ["key": .text(phone.keyID), "name_sha": .text(phoneName)]))
    if behind { decided["ak_DEMO1AAAAAAAAAAA"] = "queued" }
    approverStates = [["key": .text(device.keyID), "state": "active", "provisional_until": .null],
                      ["key": .text(phone.keyID), "state": "provisional", "provisional_until": .int(Int64(now.timeIntervalSince1970 * 1000) + 52 * 3_600_000)]]
    // the contours he signed, and their names but Work's, so that it reads "Unverified" and cannot be turned on
    if namesSigned {
      leaves.append(change("release", "contours.set", "contours", ["contours": .array(DemoContours.starter.map {
        ["id": .text($0.id), "version": .int(Int64($0.version)), "never_out": .bool($0.neverOut), "quotable_ok": .bool($0.quotableOk),
         "separate_storage": false, "deleted": false]
      })]))
    }
    for (id, name) in memoryNames where namesSigned && id != "ct_wk6t3jcz" {
      leaves.append(change("changes", "contour.name", "contour:\(id)", ["contour": .text(id), "name_sha": .text(row(name))]))
    }
    for (id, name, urgent) in [("tc_CLOSEAAA", circleNames["tc_CLOSEAAA"]!, true), ("tc_WORKAAAA", circleNames["tc_WORKAAAA"]!, false)] {
      let row = row(name)
      leaves.append(change("changes", "circle.name", "circle:\(id)", ["circle": .text(id), "name_sha": .text(row), "urgent": .bool(urgent)]))
    }
    leaves.append(change("release", "policy.set", "policy:tc_CLOSEAAA", ["circle": "tc_CLOSEAAA", "contours": ["ct_ts5v4nby"],
                                                                          "intents": ["availability": "segments", "whereabouts": "city", "plans": "segments", "recommendation": "quotable"],
                                                                          "trip_lead_days": 0, "quotes_auto": false]))
    leaves.append(change("release", "policy.set", "policy:tc_WORKAAAA", ["circle": "tc_WORKAAAA", "contours": [],
                                                                          "intents": ["availability": "free_busy_day", "meeting_request": "free_busy_day"],
                                                                          "trip_lead_days": 3, "quotes_auto": false]))
    leaves.append(change("release", "circle.members", "members:tc_CLOSEAAA", ["circle": "tc_CLOSEAAA", "people": ["pe_DANAAAAA", "pe_PRIYAAAA", "pe_NOORAAAA"]]))
    leaves.append(change("release", "circle.members", "members:tc_WORKAAAA", ["circle": "tc_WORKAAAA", "people": ["pe_MARCOAAA", "pe_SAMOAAAA"]]))
    for p in people {
      leaves.append(change("changes", "person.name", "person:\(p.id)", ["person": .text(p.id), "name_sha": .text(row(p.name))]))
      leaves.append(change("askers", "asker.invite", p.asker, ["asker": .text(p.asker), "person": .text(p.id),
                                                                          "token_sha256": .text(Bytes.hex(Bytes.random(32))), "expires_at": 0, "fingerprint": .text(fingerprint)]))
      let h = credHash(p)
      leaves.append(change("askers", "asker.pending", p.asker, ["asker": .text(p.asker), "cred_sha256": .text(h)]))
      if p.confirmed {
        leaves.append(change("askers", "asker.nonce", p.asker, ["asker": .text(p.asker), "cred_sha256": .text(h), "nonce": .text(Bytes.b64u(Bytes.random(8))),
                                                                "ts": .int(Int64(now.timeIntervalSince1970 * 1000) - 20 * 86_400_000)]))
        leaves.append(change("askers", "asker.confirm", p.asker, ["asker": .text(p.asker), "cred_sha256": .text(h)]))
      }
    }
    // Noor is suspended: her answers wait until Alex lifts it
    leaves.append(change("askers", "asker.suspend", "as_NOORAAAA", ["asker": "as_NOORAAAA", "on": true]))
    if shows == .automatic {
      leaves.append(change("release", "auto_switch.set", "auto:tc_WORKAAAA:availability", ["circle": "tc_WORKAAAA", "intent": "availability", "on": true]))
      leaves.append(change("release", "auto_switch.set", "auto:tc_CLOSEAAA:availability", ["circle": "tc_CLOSEAAA", "intent": "availability", "on": true]))
    }
    append(leaves, signer: device)
    if shows == .removal {
      approverStates[1] = ["key": .text(phone.keyID), "state": "active", "provisional_until": .null]
      remove(phone.keyID, by: recovery, at: Int64(now.timeIntervalSince1970 * 1000) - 3_600_000)
    }
    buildCards(now: now)
    if shows == .declined {
      dismissed.insert("ak_DEMO0AAAAAAAAAAA")
      declinedAt["ak_DEMO0AAAAAAAAAAA"] = Int64(now.timeIntervalSince1970 * 1000) - 60_000
    }
  }

  /// `approver.revoke` of [key] signed by [signer] at [ts], with its wraps and the audit key it sets.
  mutating func remove(_ key: String, by signer: SoftwareSigner, at ts: Int64) {
    let st = try! chains()
    let c = try! DeviceKeys.make(op: "approver.revoke", body: ["key": .text(key)], in: st, signer: signer.keyID, now: ts, held: [Self.auditSeed],
                                 agree: { deviceFiles[$0]?.string })
    let leaf = change("approvers", "approver.revoke", "approver:\(key)", c.body)
    staged = []
    let env = Envelope.make(op: "approver.revoke", key: signer.keyID, ctr: 1, heads: heads, ts: ts), (root, paths) = try! Envelope.merkle([Envelope.leafHash(leaf)])
    appendSigned(env: env, leaves: [(leaf, 0, paths[0])], sig: signer.signNow(try! Envelope.message(env: env, root: root)))
    deviceFiles[try! c.wraps.sha256()] = c.wraps.value
    auditPub = try! chains().auditPub(now: ms())
  }

  var fingerprint: String { try! Genesis.fingerprint(genesis) }

  func credHash(_ p: Person) -> String { Bytes.hex(Bytes.sha256(p.cred.publicKey.x963Representation)) }

  mutating func row(_ text: String) -> String {
    let raw = try! DCBOR.encode(["salt": .text(Bytes.salt()), "text": .text(text)])
    let h = Bytes.hex(Bytes.sha256(raw))
    content[h] = raw
    return h
  }

  func version(_ chain: String, _ obj: String, extra: [Value] = []) -> Int {
    let n = (records[chain] ?? []).filter { (try? DCBOR.decode($0))?["leaf"]?["obj"]?.string == obj }.count
    return n + extra.filter { $0["chain"]?.string == chain && $0["obj"]?.string == obj }.count
  }

  /// A change leaf with the version the demo's chains are at (counting the leaves made before it in [build]).
  var staged: [Value] = []
  mutating func change(_ chain: String, _ op: String, _ obj: String, _ body: Value) -> Value {
    let l = Envelope.changeLeaf(chain: chain, op: op, obj: obj, baseVersion: version(chain, obj, extra: staged), body: body)
    staged.append(l)
    return l
  }

  var heads: [String: String] {
    var out: [String: String] = [:]
    for c in Envelope.chains { out[c] = records[c]!.last.map { try! Chains.recordHash(DCBOR.decode($0)) } ?? fingerprint }
    return out
  }

  /// (Tests) a person bound to the owner only through a peer asker (federation, `asker.peer`): no link of their own.
  mutating func addPeerPerson(_ person: String, name: String, peer: String) {
    let device = try! SoftwareSigner(scalarHex: Self.deviceScalar)
    let leaves = [change("changes", "person.name", "person:\(person)", ["person": .text(person), "name_sha": .text(row(name))]),
                  change("askers", "asker.peer", peer, ["person": .text(person)])]
    append(leaves, signer: device)
  }

  /// Signs [leaves] as the owner's device would and appends each change leaf to its chain.
  mutating func append(_ leaves: [Value], signer: SoftwareSigner) {
    ctr += 1
    let env = Envelope.make(op: "demo.setup", key: signer.keyID, ctr: ctr, heads: heads, ts: Int64(day.timeIntervalSince1970 * 1000) - 29 * 86_400_000)
    let (root, paths) = try! Envelope.merkle(leaves.map { try! Envelope.leafHash($0) })
    let sig = signer.signNow(try! Envelope.message(env: env, root: root))
    appendSigned(env: env, leaves: leaves.enumerated().map { ($1, $0, paths[$0]) }, sig: sig)
    staged = []
  }

  mutating func appendSigned(env: Value, leaves: [(leaf: Value, index: Int, path: [String])], sig: String) {
    for l in leaves where l.leaf["t"]?.string == "change" {
      guard let chain = l.leaf["chain"]?.string, records[chain] != nil else { continue }
      let rec: Value = ["v": 1, "chain": .text(chain), "seq": .int(Int64(records[chain]!.count + 1)), "prev": .text(heads[chain]!), "env": env,
                        "leaf": l.leaf, "index": .int(Int64(l.index)), "path": .array(l.path.map { .text($0) }), "sig": .text(sig)]
      records[chain]!.append(try! DCBOR.encode(rec))
    }
  }

  func signed(_ component: String, _ kind: String, _ obj: Value) -> Value {
    let k = keys[component]!
    let sig = Bytes.b64u(try! k.signature(for: ComponentSig.message(component: component, kind: kind, obj: obj)).rawRepresentation)
    return ["obj": obj, "sig": .text(sig), "by": .text(component)]
  }

  static func ymd(_ d: Date) -> String { When.ymd(d) }

  /// An assertion made the way the asker page's browser makes one, over this exact ask.
  func assertion(_ p: Person, ask: Value, at ts: Int64) -> Value {
    let nonce = Bytes.b64u(Bytes.random(16))
    let ch = try! Asker.challenge(gateNonce: nonce, ts: ts, askSHA256: Asker.askSHA256(ask))
    let cdj = Data(#"{"type":"webauthn.get","challenge":"\#(Bytes.b64u(ch))","origin":"https://\#(Self.host)","crossOrigin":false}"#.utf8)
    let ad = Bytes.sha256(Data(Self.host.utf8)) + Data([0x05, 0, 0, 0, 9])
    let sig = try! p.cred.signature(for: ad + Bytes.sha256(cdj)).derRepresentation
    return ["cred": "demo", "authenticatorData": .text(Bytes.b64u(ad)), "clientDataJSON": .text(Bytes.b64u(cdj)), "signature": .text(Bytes.b64u(sig)),
            "gate_nonce": .text(nonce), "ts": .int(ts)]
  }

  mutating func buildCards(now: Date) {
    let ms = Int64(now.timeIntervalSince1970 * 1000)
    let cal = Calendar(identifier: .gregorian)
    func d(_ n: Int) -> String { Self.ymd(cal.date(byAdding: .day, value: n, to: now)!) }
    struct Spec {
      var person: Int; var text: String; var parts: [(String, String?, String?, String, Bool, String?)]; var body: String?; var preview: String?
      var receipt: Bool; var flag: Bool?; var risk: [(String, [String], Bool)]; var minutesAgo: Int64; var widen: Value? = nil
      /// The answer to the parts it can answer, beside one it cannot ("Send the parts I can answer").
      var partial: String? = nil
      /// desk-core's ready_reason when it holds a card the app would call ready (no first-answer proof yet), and
      /// whether the card shows the person's previous answer.
      var reason: String? = nil; var previous = true
      /// What Suslik wrote (suslik#245): its kind, the text in English, the owner's Russian, and the data parts the
      /// circle does not share; or the state it is in instead.
      var draft: (kind: String, en: String, ru: String, missing: [String])? = nil
      var drafting: (state: String, why: String?)? = nil
    }
    // Every body is one desk-core renders (frontdesk/vectors/render.json, Self.rendered), over the same parts and days:
    // DemoCirclesTests compares.
    let specs = [
      Spec(person: 0, text: "Is Alex free on Tuesday 12 or Wednesday 13 January? Thinking of dinner at ours.",
           parts: [("availability", "2027-01-12", "2027-01-13", "segments", true, nil)],
           body: Self.rendered["segments without times (no whereabouts)"], preview: Self.rendered["segments without times (no whereabouts)"],
           receipt: true, flag: false, risk: [], minutesAgo: 95,
           draft: ("answer", "Tuesday is full for me, but Wednesday evening is free. Dinner at yours sounds lovely!",
                   "Во вторник я занят весь день, а вечер среды свободен. Ужин у вас — с удовольствием!", [])),
      Spec(person: 1, text: "Will Alex be around the week of 11 January? We'd like to plan the workshop.",
           parts: [("availability", "2027-01-11", "2027-01-17", "free_busy_day", true, nil)],
           body: Self.rendered["availability by day"], preview: preview("availability by day").text, receipt: true, flag: false,
           risk: [("union", ["2027-01-14", "2027-01-15"], false)], minutesAgo: 240,
           widen: ["person": "pe_MARCOAAA", "intent": "availability", "contour": .null, "precision": "free_busy_day", "was": "none", "once_ok": true],
           draft: ("answer", "I'm busy from Tuesday to Friday that week. Monday 11 January or the weekend would work.",
                   "С вторника по пятницу на той неделе я занят. Подойдёт понедельник, 11 января, или выходные.", [])),
      Spec(person: 2, text: "Any tips for a long weekend in Porto? Alex always knows the good places.",
           parts: [("recommendation", nil, nil, "quotable", false, "policy_precision")], body: nil, preview: nil, receipt: false, flag: nil,
           risk: [("first_ask", [], false), ("unconfirmed_device", [], false)], minutesAgo: 30,
           widen: ["person": "pe_PRIYAAAA", "intent": "recommendation", "contour": .null, "precision": "quotable", "was": "none", "once_ok": true],
           draft: ("holding", "Good question! Let me think about it, and I'll send you a few places.",
                   "Хороший вопрос! Подумаю и пришлю несколько мест.", ["own_parts"])),
      // two questions in one: the app can answer the second and not the first
      Spec(person: 0, text: "Can Alex help me move a sofa? And is he free on Tuesday 12 or Wednesday 13 January?",
           parts: [("other", nil, nil, "none", false, "other"), ("availability", "2027-01-12", "2027-01-13", "segments", true, nil)],
           body: nil, preview: nil, receipt: true, flag: false, risk: [], minutesAgo: 20, partial: "segments without times (no whereabouts)",
           draft: ("answer", "I can't help with the sofa, sorry. Tuesday is full, but Wednesday evening is free.",
                   "С диваном, к сожалению, не помогу. Во вторник я занят, а вечер среды свободен.", [])),
      // answered before, but only ever in Alex's own words: no automatic answer until one standard answer is sent
      Spec(person: 3, text: "Is Alex around the week of 11 January? Planning the team offsite.",
           parts: [("availability", "2027-01-11", "2027-01-17", "free_busy_day", true, nil)],
           body: Self.rendered["availability by day"], preview: preview("availability by day").text, receipt: true, flag: false,
           risk: [], minutesAgo: 10, reason: "no_approval", previous: false,
           draft: ("answer", "Monday 11 January works for me. From Tuesday to Friday I'm busy.",
                   "Мне подходит понедельник, 11 января. Со вторника по пятницу я занят.", [])),
      // a suspended asker's ask: held, and no body (PROTOCOL.md §4); drafted once the suspension is lifted
      Spec(person: 4, text: "Is Alex free for lunch on Tuesday 12 or Wednesday 13 January?",
           parts: [("availability", "2027-01-12", "2027-01-13", "segments", true, nil)],
           body: Self.rendered["segments without times (no whereabouts)"], preview: Self.rendered["segments without times (no whereabouts)"],
           receipt: true, flag: false, risk: [], minutesAgo: 5, reason: "suspended", previous: false,
           draft: ("answer", "Tuesday is full, but lunch on Wednesday would work.", "Во вторник я занят, а в среду можно пообедать.", [])),
    ].enumerated().map { i, s -> Spec in
      var s = s
      // .drafting: Priya's still being written, and Dana's dinner not written while the allowance is paused
      if shows == .drafting, i == 2 { s.draft = nil; s.drafting = ("drafting", nil) }
      if shows == .drafting, i == 0 { s.draft = nil; s.drafting = ("failed", "paused") }
      return s
    }.map { s -> Spec in
      guard s.reason == "suspended" else { return s }
      var s = s
      if lifted.contains(people[s.person].id) { s.reason = nil; return s }  // drafted again
      s.parts = s.parts.map { ($0.0, $0.1, $0.2, $0.3, false, $0.5) }
      s.body = nil; s.preview = nil; s.flag = nil
      return s
    }
    cards = specs.enumerated().map { i, s in
      var s = s
      let p = people[s.person]
      let ask: Value = ["text": .text(s.text), "owner_only": false, "lang": "en", "tz": "Europe/Berlin"]
      let askSHA = try! Asker.askSHA256(ask)
      let at = ms - s.minutesAgo * 60_000
      let askID = "ak_DEMO\(i)AAAAAAAAAAA"
      if redrawn.contains(askID) {
        s.body = Self.rendered["segments with the asker's times"]
        s.preview = s.body
      }
      var flagEnd = ms + 7_200_000
      if shows == .warned, s.body != nil { s.flag = true }
      if shows == .unchecked, i == 0 { s.flag = nil }
      if shows == .unchecked, i == 1 { flagEnd = ms - 60_000 }
      let days: String? = s.body == nil ? nil : s.flag == true ? "blocking" : s.flag == nil ? "checking" : flagEnd < ms ? "stale" : nil
      let reason = checkHeld.contains(askID) ? "check_held" : s.reason ?? days
      let parse = signed("desk-llm-proxy", "parse", ["v": 1, "k": "parse", "ask_sha256": .text(askSHA),
                                                     "parse": ["asks": .array(s.parts.map { x in ["intent": .text(x.0), "range": x.1.map { ["from": .text($0), "to": .text(x.2!)] } ?? .null, "slot": .null, "topic": .null] }),
                                                               "about": "owner", "lang": "en"],
                                                     "translations": [], "model": "demo", "at": .int(at)])
      let told = s.parts.filter { $0.4 && AskCard.tellingIntents.contains($0.0) }
      let flag: Value = s.flag.map { signed("day-signer", "flags", ["v": 1, "k": "flags", "person": .text(p.id), "from": .text(told.compactMap(\.1).min() ?? d(0)),
                                                                     "to": .text(told.compactMap(\.2).max() ?? d(0)), "flag": .bool($0), "export_seq": 1,
                                                                     "heads": .object(heads.mapValues { .text($0) }), "not_after": .int(flagEnd)]) } ?? .null
      let card: Value = [
        "v": 1, "k": "card", "id": .text("cd_DEMO\(i)AAAAAAAAAAA"), "ask": .text(askID), "channel": "link", "asker": .text(p.asker), "person": .text(p.id),
        "circle": .text([1, 3].contains(s.person) ? "tc_WORKAAAA" : "tc_CLOSEAAA"),
        "question": ["ask": ask, "ask_sha256": .text(askSHA), "assertion": assertion(p, ask: ask, at: at)],
        "parse": parse,
        "parts": .array(s.parts.enumerated().map { n, x in
          ["n": .int(Int64(n)), "intent": .text(x.0), "range": x.1.map { ["from": .text($0), "to": .text(x.2!)] } ?? .null, "slot": .null,
           "precision": .text(x.3), "status": .text(x.4 ? "draft" : "no_draft"), "reason": x.5.map(Value.text) ?? .null, "rows": [], "quotes": []]
        }),
        "body": s.body.map { ["kind": "template", "text": .text($0), "lang": "en", "preview": .text(s.preview!),
                              "preview_lang": .text(s.preview == $0 ? "en" : lang)] } ?? .null,
        "flag": flag, "device": .text(p.confirmed ? "confirmed" : "pending"), "first": .bool(!s.receipt), "widen": s.widen ?? .null,
        "risk": .array(s.risk.map { ["code": .text($0.0), "dates": .array($0.1.map { .text($0) }), "blocking": .bool($0.2)] }),
        "ready": .bool(s.body != nil && reason == nil), "ready_reason": .text(reason ?? (s.body != nil ? "ready" : "no_draft")), "state": "open",
        "received_at": .int(at), "expires_at": .int(at + 7 * 86_400_000), "heads": .object(heads.mapValues { .text($0) }), "export_seq": 1,
        "suggestion": suggestion(s.draft, s.drafting, askSHA: askSHA, asker: p.asker, at: at),
      ]
      // desk-core's word on whether it goes by itself (suslik#270), in a demo where Work and Close friends answer
      // availability: Marco's at the next digest, Dana's dinner after tomorrow morning's (its day said)
      let release: Int64? = shows != .automatic ? nil : i == 1 ? Self.nextRelease(now) : i == 0 ? Self.tomorrowsRelease(now) : nil
      let auto: Value = release.map { ["goes": true, "release_at": .int($0), "why": .null] } ?? .null
      let receipt: Value = s.receipt ? signed("desk-gate", "receipt", ["v": 1, "k": "receipt", "ask": "ak_EARLIERAAAAAAAAA", "person": .text(p.id),
                                                                         "asker": .text(p.asker), "released_days": 2, "at": .int(ms - 9 * 86_400_000)]) : .null
      return [
        "card": signed("desk-core", "card", card), "card_sha256": .text(try! Bytes.dhash(card)), "check": .null,
        "previous": s.receipt && s.previous ? ["ask": "ak_EARLIERAAAAAAAAA",
                                 "question": .text(s.person == 0 ? "Will Alex be away on 18 or 19 January?" : "Will Alex be travelling the week of 11 January?"),
                                 "body": .text(Self.rendered[s.person == 0 ? "whereabouts, no trips" : "whereabouts by country"]!),
                                 "at": .int(ms - 9 * 86_400_000)] : .null,
        "receipt": receipt, "learned": i == 0 ? ["prefill": true, "ticked": true, "from": ["ak_EARLIERAAAAAAAAA"], "suggest_widen": .null,
                                                 "line": .text(say("learned.line", n: 3, ["person": p.name]))] : .null,
        "names": ["person": .text(p.name), "circle": .text(circleNames[[1, 3].contains(s.person) ? "tc_WORKAAAA" : "tc_CLOSEAAA"]!)], "decided": .null,
        "refusal": ["text": "Alex can't answer this one.", "preview": "Alex can't answer this one."],
        "auto": auto,
        "partial": s.partial.map { p in
          ["parts": .array(s.parts.indices.filter { s.parts[$0].4 }.map { ["n": .int(Int64($0))] }), "text": .text(Self.rendered[p]!),
           "preview": .text(preview(p).text)]
        } ?? .null,
      ]
    }
  }

  /// What the demo's drafter wrote for an ask (suslik#245, PROTOCOL.md §9 Draft), signed by desk-llm-proxy for this ask
  /// and asker: in the asker's English, with the owner's Russian as its preview when he reads Russian; or the state it
  /// is in instead (drafting, failed and why).
  func suggestion(_ d: (kind: String, en: String, ru: String, missing: [String])?, _ state: (state: String, why: String?)?, askSHA: String,
                  asker: String, at: Int64) -> Value {
    if let state { return ["state": .text(state.state), "why": state.why.map(Value.text) ?? .null, "signed": .null] }
    guard let d else { return .null }
    let draft: Value = ["v": 1, "k": "draft", "ask_sha256": .text(askSHA), "asker": .text(asker),
                        "context_sha256": .text(Bytes.hex(Bytes.sha256(Data(askSHA.utf8)))), "dropped": 0, "kind": .text(d.kind), "why": .null,
                        "text": .text(d.en), "preview": lang == "ru" ? .text(d.ru) : .null, "lang": "en",
                        // the rows it tells (none for a reply that waits for what the circle does not share)
                        "used": d.kind == "answer" ? [.text("d:\(asker)")] : [],
                        "missing": .array(d.missing.map { .text($0) }), "model": "demo", "at": .int(at + 2000)]
    return ["state": "ready", "why": .null, "signed": signed("desk-llm-proxy", "draft", draft)]
  }

  /// The demo's digests are at 09:00 and 19:00 here; an automatic answer leaves 45 minutes after the next one.
  static func nextRelease(_ now: Date) -> Int64 {
    let cal = Calendar.current
    for day in 0..<2 {
      for hour in [9, 19] {
        guard let d = cal.date(byAdding: .day, value: day, to: now),
          let at = cal.date(bySettingHour: hour, minute: 45, second: 0, of: d), at > now else { continue }
        return Int64(at.timeIntervalSince1970 * 1000)
      }
    }
    return Int64(now.timeIntervalSince1970 * 1000) + 3_600_000
  }

  /// 45 minutes after tomorrow morning's digest.
  static func tomorrowsRelease(_ now: Date) -> Int64 {
    let cal = Calendar.current
    guard let d = cal.date(byAdding: .day, value: 1, to: now), let at = cal.date(bySettingHour: 9, minute: 45, second: 0, of: d) else {
      return Int64(now.timeIntervalSince1970 * 1000) + 86_400_000
    }
    return Int64(at.timeIntervalSince1970 * 1000)
  }

  /// The cards he declined that desk-core still lists (15 minutes), each with its `declined` in desk-core's words.
  var declinedItems: [Value] {
    let now = Int64(day.timeIntervalSince1970 * 1000)
    return cards.compactMap { c in
      guard let ask = c["card"]?["obj"]?["ask"]?.string, let at = declinedAt[ask], at + 15 * 60_000 > now else { return nil }
      return c.setting("declined", ["until": .int(at + 15 * 60_000), "person": c["card"]?["obj"]?["person"] ?? .null, "title": .text(soon("declined")),
                                    "line": .text(soon("declined.line")), "tell_no": .text(soon("tellNo"))])
    }
  }

  // MARK: the routes

  mutating func handle(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) throws -> Data {
    let b = body.flatMap { try? Value.parse(json: $0) } ?? .null
    let p = path.split(separator: "/").map(String.init)
    if shows == .deskDown {
      let line = "The front desk is not reachable"
      throw GatewayError(status: 503, message: line, body: Value.object(["error": .text(line), "code": "desk_down"]).jsonData)
    }
    // the same envelope sent again (its answer was lost) is taken as the first time; every other one as desk-core takes it
    if !taken(b), let no = DemoRoutes.refusal(method, path, b, version: { version($0, $1) }, known: { content[$0] != nil },
                                              heads: b["env"] == nil ? nil : (heads, records.mapValues(\.count))) { throw no }
    switch (method, path) {
    case ("GET", "api/v1/circles/state"):
      return out(page("state", ["genesis": "done", "host_path": "terminal", "fingerprint": .text(fingerprint), "short_fingerprint": .text(Genesis.shortFingerprint(fingerprint)),
                  "asker_host": .text(Self.host), "can_invite": true, "invite_refused": .null, "approver": "approver",
                  "readers": .array(readers)]))
    case ("GET", "api/v1/logs"):
      var from: [String: Value] = [:], recs: [String: Value] = [:]
      let since = Dictionary(uniqueKeysWithValues: (query.first { $0.name == "since" }?.value ?? "").split(separator: ",").compactMap { kv -> (String, Int)? in
        let x = kv.split(separator: ":")
        return x.count == 2 ? (String(x[0]), Int(x[1]) ?? 0) : nil
      })
      for c in Envelope.chains {
        let s = min(since[c] ?? 0, records[c]!.count)
        from[c] = .int(Int64(s + 1))
        recs[c] = .array(records[c]!.dropFirst(s).map { .text(Bytes.b64u($0)) })
      }
      return out(["genesis": .text(Bytes.b64u(genesis)), "records": .object(recs), "from": .object(from),
                  "content": .object(content.mapValues { .text(Bytes.b64u($0)) }), "heads": .object(heads.mapValues { .text($0) }), "marks": .array(marks),
                  "words": [:]])
    case ("GET", "api/v1/asks"):
      let open = openCards.map { c -> Value in
        let ask = c["card"]!["obj"]!["ask"]!.string!
        guard let state = decided[ask] else { return c }
        // desk-core sends decided.<state> as it is ("Will send at {time}"); the app fills the time from slot_at
        var d: Value = ["state": .text(state), "slot_at": .int(Int64(day.timeIntervalSince1970 * 1000) + 1_200_000), "line": .text(say("decided.\(state)"))]
        if behind, state == "queued" {
          d = d.setting("waits_for", ["desk-gate"]).setting("line", .text(soon("decided.queued.waits").replacingOccurrences(of: "{reader}", with: soon("reader.desk-gate"))))
        }
        return c.setting("decided", d)
      }
      return out(page("asks", ["banner": .null, "cards": .array(open + declinedItems), "collapsed": [], "cursor": .null,
                                    "updated": .int(Int64(day.timeIntervalSince1970)), "to_confirm": .array(toConfirm)]))
    case ("GET", "api/v1/asks/digest"):
      // desk-core's digest (core_decide.digest): every count from the open cards, and its lines.<kind> for the non-zero ones
      let ms = Int64(day.timeIntervalSince1970)
      let waiting = openCards.filter { ["undone", nil].contains(decided[$0["card"]!["obj"]!["ask"]!.string!]) }.map { $0["card"]!["obj"]! }
      let ready = waiting.filter { $0["ready"]?.bool == true }
      // each card by its ready_reason's group (digest_groups.json), as desk-core counts
      let group = { (g: String) in waiting.filter { $0["ready"]?.bool != true && DigestGroups.group($0["ready_reason"]?.string ?? "") == g }.count }
      let counts: [String: Int] = ["ready": ready.count, "no_draft": group("needs_answer"), "review": group("review"), "held": group("held"), "expiring": 0]
      let lines: [Value] = ["expiring", "no_draft", "review", "held"].filter { counts[$0]! > 0 }.map {
        ["id": .text($0), "text": .text(say("lines.\($0)", n: counts[$0]!))]
      }
      return out(page("digest", ["at": .int(ms - 3600), "next_at": .int(ms + 6 * 3600), "release_at": .null,
                                      "ready": .array(ready.map { $0["id"]! }), "counts": .object(counts.mapValues { .int(Int64($0)) }),
                                      "lines": .array(lines), "expiring": [], "questions": .array(questions), "marks": .array(marks), "summary": autoSummary()]))
    case ("POST", "api/v1/asks/decisions"):
      let s = try Envelope.Signed(wire: b)
      var results: [Value] = []
      for l in s.leaves where l.leaf["t"]?.string == "decision.sender" {
        let ask = l.leaf["ask"]?.string ?? ""
        // declined: only "Tell {person} no" is taken, and then the card goes (suslik#250)
        if declinedAt[ask] != nil {
          guard l.leaf["kind"]?.string == "refusal" else {
            results.append(["ask": .text(ask), "state": "refused", "code": "declined", "slot_at": .null, "line": "You declined this question."])
            continue
          }
          declinedAt[ask] = nil
          dismissed.insert(ask)
          results.append(["ask": .text(ask), "state": "queued", "code": .null, "slot_at": .null, "line": .text(say("result.queued"))])
          continue
        }
        if shows == .redraws, let c = cards.first(where: { $0["card"]?["obj"]?["ask"]?.string == ask }), c["card_sha256"] != l.leaf["card_sha256"] {
          results.append(["ask": .text(ask), "state": "changed", "code": "stale_card", "slot_at": .null, "line": .text(say("result.changed"))])
          continue
        }
        decided[ask] = "queued"
        results.append(["ask": .text(ask), "state": "queued", "code": .null, "slot_at": .int(Int64(day.timeIntervalSince1970 * 1000) + 1_200_000),
                        "line": .text(say("result.queued"))])
      }
      appendSigned(env: s.env, leaves: s.leaves, sig: s.sig)
      return out(["results": .array(results), "applied": applied, "words": .object(words)])
    case ("POST", "api/v1/asks/dismiss"):
      // quiet, as desk-core (suslik#250): a card from an invite link stays 15 minutes, declined, for "Tell {person} no"
      for a in b["asks"]?.array ?? [] { if let s = a.string { dismissed.insert(s); declinedAt[s] = Int64(day.timeIntervalSince1970 * 1000) } }
      return out(["dismissed": b["asks"] ?? [], "words": .object(words)])
    case ("GET", "api/v1/trust-circles"):
      return out(circlesAnswer)
    case ("GET", "api/v1/askers"):
      return out(askersAnswer)
    case ("GET", "api/v1/circles-settings"):
      return out(settingsAnswer)
    // the pairing relay (core_routes pending_post, pins_post): unread, each entry gone once it is read
    case ("POST", "api/v1/approvers/pending"):
      guard Set(b.object?.keys.map { $0 } ?? []) == ["pub", "agree_pub", "mac"] else { throw GatewayError(status: 400, message: "bad_pending") }
      pendingApprover = b
      pendingPins = .null
      return out(["ok": true, "expires_in": 600])
    case ("GET", "api/v1/approvers/pending"):
      defer { pendingApprover = .null }
      return out(["pending": pendingApprover])
    case ("POST", "api/v1/approvers/pending/pins"):
      guard Set(b.object?.keys.map { $0 } ?? []) == ["pins", "mac"], b["pins"]?.object != nil else { throw GatewayError(status: 400, message: "bad_pins") }
      pendingPins = b
      return out(["ok": true])
    case ("GET", "api/v1/approvers/pending/pins"):
      defer { pendingPins = .null }
      return out(["pins": pendingPins])
    case ("GET", "api/v1/approvers/recovery"):
      guard let recoveryBlob else { throw GatewayError(status: 404, message: "Not found") }
      return out(["blob": .text(Bytes.b64u(recoveryBlob))])
    case ("GET", "api/v1/approvers/audit-keys"):
      let st = try chains()
      let agree = st.approvers.values.compactMap { a in deviceFiles[a.agreeSHA].map { (a.key, $0) } }
      let generations = st.records["approvers"]!.compactMap { r -> Value? in
        guard let sha = r.body["wraps_sha256"]?.string else { return nil }
        return ["seq": .int(Int64(r.seq)), "op": .text(r.op), "audit_pub": r.body["audit_pub"] ?? .null, "wraps_sha256": .text(sha), "wraps": deviceFiles[sha] ?? .null]
      }
      return out(["audit_pub": .text(auditPub), "recovery_pubs": .array(st.recoveryPubs(now: ms()).map { .text($0) }),
                  "agree_pubs": .object(Dictionary(uniqueKeysWithValues: agree)), "generations": .array(generations)])
    case ("GET", "api/v1/approvers"):
      return out(page("approvers", ["approvers": .array(approverStates), "revocations": .array(revocations), "rotation": .null, "counters": [:]]))
    default: break
    }
    if p.count == 5, p[2] == "asks", p[4] == "undo", method == "POST" {
      decided[p[3]] = "undone"
      try take(b)
      return out(cards.first { $0["card"]!["obj"]!["ask"]!.string == p[3] } ?? [:])
    }
    if p.count == 5, p[2] == "asks", p[4] == "check" {
      if method == "POST" {
        // as desk-core: refused when it can't be sent, and taken only when the signature is over the canonical form
        let text = BodyForm.of(b["text"]?.string ?? "")
        func refuse(_ error: String, _ extra: [String: Value] = [:]) -> GatewayError {
          GatewayError(status: 422, message: error, body: Value.object(extra.merging(["error": .text(error), "code": "not_canonical"]) { a, _ in a }).jsonData)
        }
        if text.contains("://") { throw refuse("url: U+003A COLON") }
        if let r = BodyCheck.refusal(text) { throw refuse(r.char.isEmpty ? r.code : "\(r.code): \(r.char)") }
        let sha = try AskCard.textSHA(text)
        guard try Envelope.Signed(wire: b).leaves.first?.leaf["sha256"]?.string == sha else {
          throw refuse("sign the canonical form the server answered", ["body": .text(text), "body_sha256": .text(sha)])
        }
        checks[p[3]] = text
        if shows == .redraws, cards.first?["card"]?["obj"]?["ask"]?.string == p[3] {
          redrawn.formSymmetricDifference([p[3]])   // the other draft each time
          buildCards(now: day)
        }
        return out(["state": "checking", "body": .text(text), "body_sha256": .text(try AskCard.textSHA(text)), "words": .object(words)])
      }
      guard let text = checks[p[3]] else { return out(["state": "none", "words": .object(words)]) }
      // as draftcheck.py decides: held when the answer names someone or touches a contour that never goes out; why,
      // sealed to the audit key
      let names = people.map(\.name).filter { text.contains($0) }
      let health = text.lowercased().contains("clinic"), unlabelled = text.contains(Self.unlabelled)
      let detail: Value = ["names": .array(names.map { .text($0) }), "contours": health ? ["ct_hq4m7xke"] : [], "touched": .int(health || unlabelled ? 1 : 0),
                           "hidden": .int(health || unlabelled ? 1 : 0)]
      let sealed = try Seal.seal(to: auditPub, purpose: "verdict", DCBOR.encode(detail))
      let held = !names.isEmpty || health || unlabelled
      let v = signed("draft-check", "verdict", ["v": 1, "k": "verdict", "body_sha256": .text(try AskCard.textSHA(text)),
                                                "class": .text(held ? "held" : "proceed"), "detail": .text(sealed),
                                                "at": .int(Int64(day.timeIntervalSince1970 * 1000))])
      // a held own text holds its card (check_held) until he confirms it, or writes one that passes
      if held != checkHeld.contains(p[3]) {
        if held { checkHeld.insert(p[3]) } else { checkHeld.remove(p[3]) }
        buildCards(now: day)
      }
      return out(["state": "done", "body_sha256": .text(try AskCard.textSHA(text)), "verdict": v, "words": .object(words)])
    }
    if p.count == 6, p[3] == "people", p[5] == "preview" {
      let c = cards[0]["card"]!["obj"]!.setting("ask", "preview").setting("person", .text(p[4]))
      return out(page("preview", ["card": signed("desk-core", "card", c), "card_sha256": .text(try Bytes.dhash(c))]))
    }
    // desk-core's audit rows with a seal, newest first (core_db.Audit): what he answered, a card signed, what they asked
    if p.count == 6, p[2] == "circles", p[3] == "people", p[5] == "asks", method == "GET" {
      let t = Int64(day.timeIntervalSince1970 * 1000) - 9 * 86_400_000
      let rows: [(Int64, Value)] = [
        (t + 900_000, ["do": "template", "body": .text(Self.rendered["whereabouts, no trips"]!)]), (t + 5000, ["card": .text(String(repeating: "c4", count: 32))]),
        (t, ["question": "Will Alex be away on 18 or 19 January?"]),
      ]
      return out(page("history", ["items": .array(try rows.map { at, x in
        ["ask": "ak_EARLIERAAAAAAAAA", "at": .int(at),
         "sealed": .text(try Seal.seal(to: auditPub, purpose: "audit", DCBOR.encode(x)))]
      })]))
    }
    if method != "GET" {
      // an approvers change: what came beside it checked first, as desk-core does (frontdesk/devices.py wraps_row)
      if path.hasPrefix("api/v1/approvers"), !taken(b) { try takeDevices(b) }
      // every other signed change: appended as it came
      try take(b)
      if path.hasPrefix("api/v1/askers/invites") { return out(["asker": b["leaves"]?.array?.first?["leaf"]?["body"]?["asker"] ?? .null, "host": .text(Self.host),
                                                               "fingerprint": .text(fingerprint), "expires_at": 0, "applied": applied]) }
      return out(["applied": applied, "words": .object(words)])
    }
    throw GatewayError(status: 404, message: "Not found")
  }

  /// (Tests) the server's clock, where it is not this device's.
  var clock: Int64?
  private func ms() -> Int64 { clock ?? Int64(Date().timeIntervalSince1970 * 1000) }

  /// The chains as every reader replays them, settled now.
  func chains() throws -> Chains.State {
    var st = try Chains.verify(genesis: genesis, records: records, pinned: fingerprint)
    Chains.settleRotations(&st, now: ms())
    return st
  }

  /// The wraps and the new device's key posted beside an approvers change: kept when they are exactly the ones the
  /// record names and for exactly the devices and recovery keys it must reach, else 422 `bad_wraps`. A device whose key
  /// is lost here may be left out.
  mutating func takeDevices(_ b: Value) throws {
    let s = try Envelope.Signed(wire: b)
    guard let leaf = s.leaves.first(where: { $0.leaf["chain"]?.string == "approvers" })?.leaf, let op = leaf["op"]?.string, let body = leaf["body"] else { return }
    func refuse(_ why: String) -> GatewayError {
      GatewayError(status: 422, message: why, body: Value.object(["error": .text(why), "code": "bad_wraps"]).jsonData)
    }
    let st = try chains()
    guard let w = DeviceKeys.Wraps(b["wraps"]), try w.sha256() == body["wraps_sha256"]?.string else { throw refuse("wraps") }
    if op == "approver.add" {
      guard let pub = b["agree_pub"]?.string, DeviceKeys.sha(pub) == body["agree_sha256"]?.string else { throw refuse("agree_pub") }
      deviceFiles[DeviceKeys.sha(pub)!] = .text(pub)
    }
    let all = st.wrapDevices(op: op, body: body, signer: s.env["key"]?.string ?? "", now: ms())
    let need = all.filter { op == "approver.add" || deviceFiles[st.approvers[$0]?.agreeSHA ?? ""] != nil }
    guard need.isSubset(of: Set(w.devices.keys)), Set(w.devices.keys).isSubset(of: all),
      Set(w.recovery.keys) == Set(st.wrapRecovery(op: op, body: body, now: ms()).compactMap(DeviceKeys.sha))
    else { throw refuse("devices") }
    // the record itself must replay, as desk-core checks before it appends
    var after = self
    after.appendSigned(env: s.env, leaves: s.leaves, sig: s.sig)
    do { auditPub = try after.chains().auditPub(now: ms()) } catch {
      throw GatewayError(status: 422, message: "\(error)", body: Value.object(["error": .text("\(error)"), "code": "bad_body"]).jsonData)
    }
    deviceFiles[try w.sha256()] = w.value
  }

  /// Whether this very envelope is on the chains already.
  func taken(_ b: Value) -> Bool {
    guard let leaf = (try? Envelope.Signed(wire: b))?.leaves.first?.leaf, let chain = leaf["chain"]?.string else { return false }
    return (records[chain] ?? []).contains { (try? DCBOR.decode($0))?["leaf"] == leaf }
  }

  mutating func take(_ b: Value) throws {
    guard b["env"] != nil, !taken(b) else { return }
    let s = try Envelope.Signed(wire: b)
    for (h, row) in b["content"]?.object ?? [:] {
      if let r = try? DCBOR.encode(row), Bytes.hex(Bytes.sha256(r)) == h { content[h] = r }
    }
    appendSigned(env: s.env, leaves: s.leaves, sig: s.sig)
    // a lifted suspension: that person's held cards are drafted again, as desk-core does
    let lifts = s.leaves.compactMap { l -> String? in
      guard l.leaf["op"]?.string == "asker.suspend", l.leaf["body"]?["on"]?.bool == false, let a = l.leaf["body"]?["asker"]?.string else { return nil }
      return people.first { $0.asker == a }?.id
    }
    if !lifts.isEmpty {
      lifted.formUnion(lifts)
      buildCards(now: day)
    }
  }

  /// The cards not dismissed: what GET asks lists, and what every count is taken from.
  var openCards: [Value] { cards.filter { c in !dismissed.contains(c["card"]!["obj"]!["ask"]!.string!) } }

  var applied: Value { ["records": [], "heads": .object(heads.mapValues { .text($0) }), "marks": .array(marks)] }

  var marks: [Value] { ["desk-gate", "desk-export"].map(mark) }

  /// What [r] has read: everything, or all but the newest release record while it is behind.
  func mark(_ r: String) -> Value {
    var seqs = Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, Value.int(Int64(records[$0]!.count))) }), read = heads.mapValues { Value.text($0) }
    if behind, r == "desk-gate", let last = records["release"]?.last, let prev = (try? DCBOR.decode(last))?["prev"] {
      seqs["release"] = .int(Int64(records["release"]!.count - 1))
      read["release"] = prev
    }
    return signed(r, "mark", ["v": 1, "k": "mark", "reader": .text(r), "seqs": .object(seqs), "heads": .object(read),
                              "at": .int(Int64(day.timeIntervalSince1970 * 1000))])
  }

  /// `readers` of circles/state (core_readers.readers).
  var readers: [Value] {
    [("desk-gate", 60), ("day-signer", 300), ("desk-export", 1200), ("draft-check", nil)].map { (r: String, late: Int64?) in
      let waits = behind && r == "day-signer"
      return ["reader": .text(r), "name": .text(soon("reader.\(r)")), "state": waits ? "waiting" : "ok",
              "since": waits ? .int(Int64(day.timeIntervalSince1970 * 1000) - 3_600_000) : .null, "why": waits ? "It lost track of your signed changes and waits for your signature. Until then it lets nothing out." : .null,
              "mark": ["desk-gate", "desk-export"].contains(r) ? mark(r) : .null, "late_after_s": late.map(Value.int) ?? .null]
    }
  }

  /// What the demo's memory has with no label yet: an answer that mentions it is held, with only a count for a reason.
  static let unlabelled = "lake house"

  /// One of desk-core's words, or the one this app holds until it is vendored.
  func soon(_ k: String) -> String { words[k]?.string ?? (CirclesModel.pendingWords[k] ?? CirclesModel.pendingConfirmWords[k]).flatMap { $0[lang] ?? $0["en"] } ?? "" }

  /// The day signer's words for its questions, from its language pack (jagajaga/suslik frontdesk/lang/en.json and
  /// ru.json, "digest.*"): it writes them in the owner's language, inside the seal.
  static let daySignerWords: [String: [String: String]] = [
    "en": ["digest.calendar": "Is this your calendar? {name}", "digest.calendar_detail": "{account} · {events} upcoming events",
           "digest.mine": "Mine", "digest.shared": "Shared (family, partner)", "digest.not_mine": "Not mine",
           "digest.seen": "Calendar changes since you last looked: {count}", "digest.seen_line": "{date} {when} · {title}", "digest.new": "new",
           "digest.changed": "changed", "digest.removed": "removed from the calendar", "digest.allday": "all day", "digest.seen_all": "Seen all"],
    "ru": ["digest.calendar": "Это ваш календарь? {name}", "digest.calendar_detail": "{account} · событий впереди: {events}",
           "digest.mine": "Мой", "digest.shared": "Общий (семья, партнёр)", "digest.not_mine": "Не мой",
           "digest.seen": "Изменения в календаре с прошлого просмотра: {count}", "digest.seen_line": "{date} {when} · {title}", "digest.new": "новое",
           "digest.changed": "изменено", "digest.removed": "удалено из календаря", "digest.allday": "весь день", "digest.seen_all": "Всё просмотрено"],
  ]

  /// A calendar's hash, as the day signer names it.
  static func calendarHash(_ id: String) -> String { Bytes.hex(Bytes.sha256(Data(id.utf8))) }
  static let mainCalendar = calendarHash("alex@alex-example.net"), familyCalendar = calendarHash("family@alex-example.net")

  /// [plain] as a question of the day signer's (desk_digest.publish): its id the hash of the plaintext, the plaintext sealed to
  /// the audit key, the seal's text hashed and signed.
  func question(_ plain: Value, seq: Int64) -> Value? {
    guard let sealed = try? Seal.seal(to: auditPub, purpose: "digest", DCBOR.encode(plain)), let id = try? Bytes.dhash(plain).prefix(32)
    else { return nil }
    let obj: Value = ["v": 1, "k": "digest", "id": .text(String(id)), "kind": plain["kind"]!, "seq": .int(seq),
                      "sealed_sha256": .text(Bytes.hex(Bytes.sha256(Data(sealed.utf8))))]
    return ["id": .text(String(id)), "from": "day-signer", "item": signed("day-signer", "digest", obj), "sealed": .text(sealed)]
  }

  /// The digest's questions (desk_digest.horizon_questions): the calendar nobody sorted yet, by its own name and account,
  /// and the calendar changes since he last looked, until each is answered.
  var questions: [Value] {
    let t = Self.daySignerWords[lang] ?? Self.daySignerWords["en"]!
    func fill(_ k: String, _ args: [String: String]) -> String { args.reduce(t[k]!) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) } }
    var out: [Value] = []
    if version("changes", "calendar:\(Self.familyCalendar)") == 0 {
      let name = lang == "ru" ? "Семья" : "Family"
      let answers: [Value] = ["mine", "shared", "not_mine"].map { cls in
        ["id": .text(cls), "label": .text(t["digest.\(cls)"]!),
         "change": ["chain": "changes", "op": "calendar.classify", "obj": .text("calendar:\(Self.familyCalendar)"),
                    "body": ["calendar": .text(Self.familyCalendar), "class": .text(cls)]]]
      }
      if let q = question(["v": 1, "kind": "calendar", "text": .text(fill("digest.calendar", ["name": name])), "name": .text(name),
                           "detail": .text(fill("digest.calendar_detail", ["account": "family@alex-example.net", "events": "14"])),
                           "answers": .array(answers)], seq: 1) { out.append(q) }
    }
    if version("changes", "seen") == 0 {
      // one of each kind; the removed one has no title (the day signer keeps none)
      let ru = lang == "ru"
      let rows: [(id: String, kind: String, date: String, time: String, title: String?)] = [
        ("ev_DENTIST", "new", ru ? "вт, 12 янв" : "Tue 12 Jan", "08:30", ru ? "Завтрак с командой" : "Team breakfast"),
        ("ev_OFFSITE", "changed", ru ? "ср, 13 янв" : "Wed 13 Jan", t["digest.allday"]!, ru ? "Мастерская в Порту" : "Workshop in Porto"),
        ("ev_CALL", "removed", ru ? "пт, 15 янв" : "Fri 15 Jan", "17:00", nil),
      ]
      let items: [Value] = rows.map { r in
        r.kind == "removed" ? [.text(r.id), "", ""] : [.text(r.id), "2026-12-15T09:00:00Z", .text(Bytes.hex(Bytes.sha256(Data(r.id.utf8))))]
      }
      let entries: [Value] = zip(rows, items).map { r, item in
        ["item": item, "kind": .text(r.kind), "label": .text(t["digest.\(r.kind)"]!), "date": .text(r.date), "time": .text(r.time),
         "title": r.title.map(Value.text) ?? .null]
      }
      let lines = rows.map { r in fill("digest.seen_line", ["date": r.date, "when": r.time, "title": r.title ?? "(\(t["digest.\(r.kind)"]!))"]) }
      if let q = question(["v": 1, "kind": "seen", "text": .text(fill("digest.seen", ["count": String(rows.count)])),
                           "detail": .text(lines.joined(separator: "\n")), "entries": .array(entries),
                           "answers": [["id": "seen_all", "label": .text(t["digest.seen_all"]!),
                                        "change": ["chain": "changes", "op": "calendar.seen", "obj": "seen", "body": ["items": .array(items)]]]]], seq: 2) {
        out.append(q)
      }
    }
    for (i, kind) in unbuiltKinds.enumerated() {
      if let q = question(["v": 1, "kind": .text(kind), "text": "Is this a trip? Porto, Fri 22 Jan – Sun 24 Jan", "detail": "From 3 events in your calendar.",
                           "answers": [["id": "yes", "label": "Yes, a trip",
                                        "change": ["chain": "release", "op": "trip.confirm", "obj": "trip:tr_PORTO", "body": ["trip": "tr_PORTO"]]]]],
                          seq: Int64(3 + i)) { out.append(q) }
    }
    return out
  }

  var circlesAnswer: Value {
    var ids: [String] = []
    var list: [Value] = []
    for raw in records["changes"]! + records["release"]! {
      guard let r = try? DCBOR.decode(raw), let c = r["leaf"]?["body"]?["circle"]?.string, !ids.contains(c) else { continue }
      ids.append(c)
    }
    for id in ids { list.append(["id": .text(id), "members": [], "policy": [:], "urgent": false, "budgets": .null,
                                 "auto": .array(["availability", "whereabouts", "plans", "meeting_request", "recommendation"].enumerated().map { i, x in
                                   ["intent": .text(x), "on": false, "allowed": .bool(x != "recommendation"), "unedited_in_row": .int(Int64([23, 7, 4, 0, 0][i])),
                                    "recommended": .bool(i == 0),
                                    "line": .text(say("auto.line", n: [23, 7, 4, 0, 0][i], ["total": "20"]))]
                                 }), "names": [:]]) }
    return page("circles", [
            "circles": .array(list),
            "intents": [["id": "availability", "precisions": ["none", "free_busy_day", "free_busy_travel_day", "segments"]],
                        ["id": "whereabouts", "precisions": ["none", "country", "city"]],
                        ["id": "plans", "precisions": ["none", "free_busy_day", "free_busy_travel_day", "segments"]],
                        ["id": "meeting_request", "precisions": ["none", "free_busy_day", "free_busy_travel_day", "segments"]],
                        ["id": "recommendation", "precisions": ["none", "quotable"]], ["id": "preference", "precisions": ["none", "quotable"]],
                        ["id": "status", "precisions": ["none", "quotable"]]],
            "presets": [["id": "p1", "policy": ["contours": [], "intents": ["availability": "free_busy_day"], "trip_lead_days": 3, "quotes_auto": false],
                         "line": "Only whether you are free, by day"]],
            "contours": .array(contourList),
            "versions": [:]])
  }

  /// GET trust-circles' contours: the flags as last signed, the newest signed name's hash, and Memory's own name.
  private var contourList: [Value] {
    var flags: [String: Value] = [:], names: [String: Value] = [:]
    for raw in records["changes"]! + records["release"]! {
      guard let leaf = (try? DCBOR.decode(raw))?["leaf"], let b = leaf["body"] else { continue }
      if leaf["op"]?.string == "contours.set" { flags = [:]; for c in b["contours"]?.array ?? [] { if let id = c["id"]?.string { flags[id] = c } } }
      if leaf["op"]?.string == "contour.name", let id = b["contour"]?.string { names[id] = b["name_sha"] }
    }
    return memoryNames.map { c in
      let starter = DemoContours.starter.first { $0.id == c.id }
      return ["id": .text(c.id), "never_out": flags[c.id]?["never_out"] ?? .bool(starter?.neverOut == true),
              "quotable_ok": flags[c.id]?["quotable_ok"] ?? .bool(starter?.quotableOk == true),
              "name_sha": names[c.id] ?? .null, "unsigned_name": .text(c.name)]
    }
  }

  /// Each person's phone as the askers chain folds it now (desk-core's state words): pending, nonce_sent, confirmed or
  /// revoked, and registered for one the chain does not name.
  func deviceState(_ p: Person) -> String {
    var l = CirclesLedger()
    l.state = try? chains()
    guard let a = l.askerFold[p.asker] else { return "registered" }
    switch a.revoked ? .revoked : a.creds[credHash(p)] {
    case .pending: return "pending"
    case .nonceSent: return "nonce_sent"
    case .confirmed: return "confirmed"
    case .revoked: return "revoked"
    case nil: return "registered"
    }
  }

  /// desk-core's to-do of phones to confirm (desk_todo.to_confirm, GET /v1/asks `to_confirm`): every phone that opened
  /// an invite and that the askers chain has neither confirmed nor revoked. The demo serves Priya's one question as a
  /// card all the same, the case of a card from a phone not confirmed (AskCard.awaitsConfirm), so nothing more waits
  /// behind her phone: `held` is 0 and its line asks only for the confirm.
  var toConfirm: [Value] {
    people.compactMap { p -> Value? in
      let state = deviceState(p)
      guard !["confirmed", "revoked"].contains(state) else { return nil }
      return ["asker": .text(p.asker), "person": .text(p.id), "circle": "tc_CLOSEAAA", "circles": ["tc_CLOSEAAA"], "cred_sha256": .text(credHash(p)),
              "cred_pub": .text(Bytes.b64u(p.cred.publicKey.x963Representation)), "state": .text(state),
              "opened_at": .int(Int64(day.timeIntervalSince1970 * 1000) - 86_400_000 * 3), "held": 0, "line": .text(soon("confirm.line.none"))]
    }
  }

  var askersAnswer: Value {
    page("askers", [
     "host": .text(Self.host), "can_invite": true, "invite_refused": .null,
     "people": .array(people.map { p in
       ["id": .text(p.id), "circle": .null, "registry_id": .null, "names": ["person": .text(p.name)], "widenings": [],
        "invites": [["asker": .text(p.asker), "state": "used", "expires_at": 0, "opened_at": .int(Int64(day.addingTimeInterval(-9 * 86400).timeIntervalSince1970 * 1000)),
                     "line": .text(say("line.invite.used"))]],
        "devices": [["asker": .text(p.asker), "cred_sha256": .text(credHash(p)), "cred_pub": .text(Bytes.b64u(p.cred.publicKey.x963Representation)),
                     "state": .text(deviceState(p)), "registered_at": .int(Int64(day.timeIntervalSince1970 * 1000) - 86_400_000 * 3),
                     // Dana's passkey was used to sign in somewhere else: desk-gate refused it (copied_at, line.device.copied)
                     "copied_at": p.id == "pe_DANAAAAA" ? .int(Int64(day.timeIntervalSince1970 * 1000) - 3_600_000) : .null,
                     "line": .text(say(p.id == "pe_DANAAAAA" ? "line.device.copied" : "line.device.\(deviceState(p))"))]],
        "budgets": .null, "held": false,
        "summary": ["released_days": .int(p.confirmed ? 12 : 0), "released_trips": 0,
                    "line": .text(say("line.summary", ["days": p.confirmed ? "12" : "0", "trips": "0"]))]]
     })])
  }

  var settingsAnswer: Value {
    page("settings", ["owner_name": ["value": needsSigned ? "Alex" : .null], "digest": ["times": ["09:00", "19:00"]],
     "quiet": ["from": "22:00", "to": "08:00"], "delivery": "slots", "send_now_line": .text(say("send_now")), "urgent": ["tc_CLOSEAAA"],
     "wording": [],
     // desk-core's lines (core_routes settings): a sorted calendar's class, the question for an unsorted one
     "calendars": [["id": .text(Self.mainCalendar), "class": "mine", "line": .text(say("mine"))],
                   ["id": .text(Self.familyCalendar), "class": .null, "line": .text(say("isThisYourCalendar"))]],
     "segments": ["sha": .null], "trips": .array(foundTrips),
     "budgets": [:],
     "asker_host": ["name": .text(Self.host), "can_set": false, "line": .text(say("line.askerHost", ["host": Self.host]))],
     "auto_explainer": ["title": .text(say("title.auto")), "text": .text(say("auto.explainer"))]])
  }

  /// The trip the demo's Suslik found in his calendar (suslik#247; invented: five days in Varmond), by trip_detect's kind
  /// of id, until he says it is not right.
  static let foundTrip = "tf_5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"
  var foundTrips: [Value] {
    let said = records["release"]!.contains { raw in (try? DCBOR.decode(raw))?["leaf"]?["obj"]?.string == "trip:\(Self.foundTrip)" }
    guard !said else { return [] }
    let cal = Calendar(identifier: .gregorian)
    func d(_ n: Int) -> String { Self.ymd(cal.date(byAdding: .day, value: n, to: day)!) }
    return [["id": .text(Self.foundTrip), "sha": .null, "state": "candidate", "from": .text(d(20)), "to": .text(d(24)), "country": "PT",
             "city": "Varmond", "sources": ["calendar"], "line": .text(soon("line.trip.found"))]]
  }

  func out(_ v: Value) -> Data { v.jsonData }

  /// desk-core's words for these screens, as an English server sends them in every answer: its own file
  /// (frontdesk/core_words.json), vendored with the vectors (scripts/sync-circles-vectors.sh), never written here.
  /// The bodies desk-core renders for the demo's parts, by their render.json case: byte for byte its own (the asker's
  /// days as "Tue 12 Jan", the owner's name), never the demo's wording.
  /// Today's automatic answers as desk-core keeps them (core_sched.add_summary): counts beside one sealed part per
  /// release run, each sealed to the audit key (purpose digest); the app opens and merges them.
  func autoSummary() -> Value {
    let d = When.ymd(day)
    let runs: [(sent: [Value], fell: [Value])] = [
      // the preview is the owner's-language render, here the body itself (an English owner, an English asker)
      ([["ask": "ak_AUTO0001", "person": "pe_MARCOAAA", "intent": "whereabouts", "body": .text(Self.rendered["whereabouts by country"]!),
         "preview": .text(Self.rendered["whereabouts by country"]!)]], []),
      ([], [["ask": "ak_AUTO0002", "person": "pe_PRIYAAAA", "reason": "unconfirmed"], ["ask": "ak_AUTO0003", "person": "pe_SAMOAAAA", "reason": "no_approval"]]),
    ]
    let sealed: [Value] = runs.compactMap { r in
      let part: Value = ["v": 1, "k": "auto_summary", "day": .text(d), "sent": .array(r.sent), "fell_back": .array(r.fell)]
      return (try? Seal.seal(to: auditPub, purpose: "digest", DCBOR.encode(part))).map { .text($0) }
    }
    return ["day": .text(d), "sent": .int(Int64(runs.map(\.sent.count).reduce(0, +))),
            "fell_back": .int(Int64(runs.map(\.fell.count).reduce(0, +))), "sealed": .array(sealed)]
  }

  static let rendered: [String: String] = [
    "availability by day": "Alex is mostly free on Mon 11 Jan, Sat 16 Jan–Sun 17 Jan.\nAlex is busy on Tue 12 Jan–Fri 15 Jan.",
    "segments without times (no whereabouts)":
      "Tue 12 Jan: busy all day.\nWed 13 Jan: Alex's morning busy; afternoon and evening mostly free.",
    "segments with the asker's times":
      "Tue 12 Jan: busy all day.\nWed 13 Jan: Alex's morning (03:00–08:00 your time) busy; afternoon and evening (08:00–18:00 your time) mostly free.",
    "whereabouts by country": "Alex is away in Freedonia, Thu 14 Jan–Fri 15 Jan.",
    "whereabouts, no trips": "Alex has no trips to share for Mon 18 Jan–Tue 19 Jan.",
  ]
  /// The owner's-language previews desk-core renders beside an English body (render.json's "in English, preview in
  /// Russian" cases), by the body's case: a Russian owner reads these under what goes to an English asker.
  static let renderedPreviews: [String: [String: String]] = [
    "ru": ["availability by day": "Alex: в основном свободно — пн, 11 янв; сб, 16 янв – вс, 17 янв.\nAlex: занято — вт, 12 янв – пт, 15 янв."],
  ]
  /// The preview desk-core renders for [case] for this owner: his language's, or the body itself where render.json
  /// has none (then the app shows no second line).
  func preview(_ name: String) -> (text: String, lang: String) {
    if let p = Self.renderedPreviews[lang]?[name] { return (p, lang) }
    return (Self.rendered[name]!, "en")
  }

  static let deviceLang = Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "en"
  private static let allWords: Value = (try? Value.parse(json: Data(DemoCoreWordsData.json.utf8))) ?? [:]
  /// desk-core's words in [lang], English when the file has no such language; `pseudoLang`'s are English made long.
  static func words(_ lang: String) -> [String: Value] {
    if lang == pseudoLang { return words("en").mapValues { $0.string.map { .text(pseudo($0)) } ?? $0 }.merging(["lang": "en"]) { $1 } }
    return (allWords[lang] ?? allWords["en"])?.object ?? [:]
  }

  /// A long pseudo-language for the layout guards (CirclesLayoutPhoneTests): every word of desk-core's about 40% longer
  /// than its English and accented, as a long language would run, its {placeholders} kept as they are.
  static let pseudoLang = "en-XA"
  static func pseudo(_ s: String) -> String {
    var out = "", inBraces = false
    for c in s {
      if c == "{" { inBraces = true } else if c == "}" { inBraces = false }
      out.append(inBraces ? c : (["a": "á", "e": "é", "i": "í", "o": "ö", "u": "ü", "A": "Å", "E": "É", "O": "Ö"] as [Character: Character])[c] ?? c)
    }
    return s.contains(where: \.isLetter) ? out + " " + String(repeating: "ẍ", count: max(2, s.count * 2 / 5)) : out
  }
  /// In the device's language (what a demo made without one speaks).
  static var words: [String: Value] { words(deviceLang) }
  /// In this demo owner's language, as desk-core sends them (its owner_lang).
  var words: [String: Value] { Self.words(lang) }

  /// One of desk-core's words in the owner's language, its placeholders filled.
  func say(_ k: String, _ args: [String: String] = [:]) -> String {
    args.reduce(words[k]?.string ?? "") { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
  }
  func say(_ k: String, n: Int, _ args: [String: String] = [:]) -> String {
    args.reduce(Plural.word(words.compactMapValues(\.string), k, n: n)) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
  }
  /// A screen's answer as desk-core's page() makes it: title.<screen>, text.<screen>, empty.<screen> and the words.
  func page(_ screen: String, _ extra: [String: Value]) -> Value {
    var out: [String: Value] = ["title": .text(say("title.\(screen)")), "text": .text(say("text.\(screen)")), "words": .object(words)]
    if words["empty.\(screen)"] != nil { out["empty"] = .text(say("empty.\(screen)")) }
    for (k, v) in extra { out[k] = v }
    return .object(out)
  }

  /// One of desk-core's words, its placeholders filled.
  static func word(_ k: String, _ args: [String: String] = [:]) -> String {
    args.reduce(words[k]?.string ?? "") { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
  }
  /// A counted word as desk-core writes it: its plural form for [n] (Plural.word), then the other placeholders.
  static func word(_ k: String, n: Int, _ args: [String: String] = [:]) -> String {
    args.reduce(Plural.word(words.compactMapValues(\.string), k, n: n)) { $0.replacingOccurrences(of: "{\($1.key)}", with: $1.value) }
  }

}

extension DemoBackend: DemoCirclesGenesis {
  func circlesFingerprint() async -> String? { account.circles.fingerprint }
  /// (Tests) adds digest questions of [kinds] no server builds.
  func addUnbuiltDigestKinds(_ kinds: [String]) { account.circles.unbuiltKinds = kinds }
  /// (Tests) the demo as it is when [c] happens on the server.
  func show(_ c: DemoCircles.Case) { account.circles = DemoCircles(lang: account.circles.lang, shows: c) }
  /// (Tests) a person bound only through the peer asker [peer].
  func addPeerPerson(_ person: String, name: String, peer: String) { account.circles.addPeerPerson(person, name: name, peer: peer) }
  /// (Tests) the Memory page's contours as [change] leaves them, with nothing signed for it.
  func changeMemory(_ change: @Sendable (inout [DemoContours.C]) -> Void) { change(&account.contours.contours) }
  /// (Tests) the server loses [key]'s key-agreement key file.
  func loseAgreeKey(_ key: String) { account.circles.deviceFiles[(try? account.circles.chains().approvers[key]?.agreeSHA) ?? ""] = nil }
  /// (Tests) the audit key everything is sealed to now.
  func auditPub() -> String { account.circles.auditPub }
  /// (Tests) the server's clock at [now]: a rotation whose day is over counts. → the audit key in force.
  func settle(at now: Int64) throws -> String {
    account.circles.auditPub = try account.circles.chains().auditPub(now: now)
    return account.circles.auditPub
  }
  /// (Tests) what GET /v1/approvers says of each approving device, and the recovery revocations waiting.
  func setApprovers(_ states: [Value], revocations: [Value] = []) {
    account.circles.approverStates = states
    account.circles.revocations = revocations
  }

  func circlesData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) throws -> Data {
    account.circles.memoryNames = account.contours.contours.map { ($0.id, $0.name) }
    return try account.circles.handle(method, path, query: query, body: body)
  }

  /// Whether [path] is one of the circles owner routes the demo answers.
  nonisolated static func isCircles(_ path: String) -> Bool {
    ["api/v1/circles", "api/v1/asks", "api/v1/trust-circles", "api/v1/askers", "api/v1/circles-settings", "api/v1/approvers", "api/v1/logs"]
      .contains { path == $0 || path.hasPrefix($0 + "/") }
  }
}
