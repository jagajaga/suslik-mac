import CirclesCore
import CryptoKit
import Foundation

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
  var decided: [String: String] = [:]
  var ctr: Int64 = 0
  var pending: [String: Value] = [:]
  var checks: [String: String] = [:]
  var day: Date = Date()
  /// Connected Susliks (DemoPeers.swift).
  var peerState = DemoPeers()

  static let deviceScalar = ApproverDevice.demoScalar
  static let auditSeed = ApproverDevice.demoAuditSeed
  static let host = "ask.alex-example.net"

  init() { build(now: Date()) }

  // MARK: building the demo's state

  mutating func build(now: Date) {
    day = now
    for c in ["desk-core", "desk-gate", "desk-export", "day-signer", "desk-llm-proxy", "draft-check"] { keys[c] = P256.Signing.PrivateKey() }
    let device = try! SoftwareSigner(scalarHex: Self.deviceScalar)
    let recovery = SoftwareSigner()
    let g: Value = [
      "v": 1,
      "approvers": [["key": .text(device.keyID), "pub": .text(device.pub), "kind": "hardware"],
                    ["key": .text(recovery.keyID), "pub": .text(recovery.pub), "kind": "recovery"]],
      "audit_pub": .text(try! Seal.publicKey(seed: Self.auditSeed)), "recovery_pub": .text(try! Seal.publicKey(seed: Data(repeating: 7, count: 32))),
      "components": .object(keys.mapValues { .text(Keys.pub($0.publicKey)) }), "blob_sha256": .text(String(repeating: "e5", count: 32)),
      "ts": .int(Int64(now.timeIntervalSince1970 * 1000) - 30 * 86_400_000), "hmac": "",
    ]
    genesis = try! DCBOR.encode(g)
    // the owner's records, signed by the demo device
    people = [("pe_DANAAAAA", "Dana Whitfield", "as_DANAAAAA", true), ("pe_MARCOAAA", "Marco Rossi", "as_MARCOAAA", true),
              ("pe_PRIYAAAA", "Priya Nair", "as_PRIYAAAA", false)].map { Person(id: $0.0, name: $0.1, asker: $0.2, cred: P256.Signing.PrivateKey(), confirmed: $0.3) }
    var leaves: [Value] = [change("release", "owner.name", "owner.name", ["name": "Alex", "lang": "en"])]
    for (id, name, urgent) in [("tc_CLOSEAAA", "Close friends", true), ("tc_WORKAAAA", "Work", false)] {
      let row = row(name)
      leaves.append(change("changes", "circle.name", "circle:\(id)", ["circle": .text(id), "name_sha": .text(row), "urgent": .bool(urgent)]))
    }
    leaves.append(change("release", "policy.set", "policy:tc_CLOSEAAA", ["circle": "tc_CLOSEAAA", "contours": ["ct_ts5v4nby"],
                                                                          "intents": ["availability": "segments", "whereabouts": "city", "plans": "segments", "recommendation": "quotable"],
                                                                          "trip_lead_days": 0, "quotes_auto": false]))
    leaves.append(change("release", "policy.set", "policy:tc_WORKAAAA", ["circle": "tc_WORKAAAA", "contours": [],
                                                                          "intents": ["availability": "free_busy_day", "meeting_request": "free_busy_day"],
                                                                          "trip_lead_days": 3, "quotes_auto": false]))
    leaves.append(change("release", "circle.members", "members:tc_CLOSEAAA", ["circle": "tc_CLOSEAAA", "people": ["pe_DANAAAAA", "pe_PRIYAAAA"]]))
    leaves.append(change("release", "circle.members", "members:tc_WORKAAAA", ["circle": "tc_WORKAAAA", "people": ["pe_MARCOAAA"]]))
    for p in people {
      leaves.append(change("changes", "person.name", "person:\(p.id)", ["person": .text(p.id), "name_sha": .text(row(p.name))]))
      leaves.append(change("askers", "asker.invite", p.asker, ["asker": .text(p.asker), "person": .text(p.id),
                                                                          "token_sha256": .text(Bytes.hex(Bytes.random(32))), "expires_at": 0, "fingerprint": .text(fingerprint)]))
      let h = credHash(p)
      leaves.append(change("askers", "asker.pending", p.asker, ["asker": .text(p.asker), "cred_sha256": .text(h)]))
      if p.confirmed { leaves.append(change("askers", "asker.confirm", p.asker, ["asker": .text(p.asker), "cred_sha256": .text(h)])) }
    }
    peerState.build(nowMs: Int64(now.timeIntervalSince1970 * 1000))
    let peers = peerState
    leaves += peers.leaves { change($0, $1, $2, $3) }
    append(leaves, signer: device)
    buildCards(now: now)
  }

  var fingerprint: String { Genesis.fingerprint(genesis) }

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
    for c in Envelope.chains { out[c] = records[c]!.last.map { Bytes.hex(Bytes.sha256($0)) } ?? fingerprint }
    return out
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

  static func ymd(_ d: Date) -> String {
    let f = DateFormatter()
    f.calendar = Calendar(identifier: .gregorian)
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
  }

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
    let friday = d(((6 - cal.component(.weekday, from: now)) + 7) % 7 + 7)
    struct Spec {
      var person: Int; var text: String; var parts: [(String, String?, String?, String, Bool, String?)]; var body: String?; var preview: String?
      var receipt: Bool; var flag: Bool?; var risk: [(String, [String], Bool)]; var minutesAgo: Int64; var widen: Value? = nil
      var refusal = true
    }
    let specs = [
      Spec(person: 0, text: "Is Alex free next Friday evening? Thinking of dinner at ours.",
           parts: [("availability", friday, friday, "segments", true, nil)],
           body: "Alex on Friday \(friday): morning busy, afternoon mostly free, evening mostly free.",
           preview: "Friday \(friday): morning busy, afternoon mostly free, evening mostly free.", receipt: true, flag: false, risk: [],
           minutesAgo: 95),
      Spec(person: 1, text: "Will Alex be around in the first week of next month? We'd like to plan the workshop.",
           parts: [("availability", d(20), d(26), "free_busy_day", true, nil)],
           body: "Alex, \(d(20)) to \(d(26)): mostly free on 5 days, busy on 2.",
           preview: "\(d(20)) to \(d(26)): mostly free on 5 days, busy on 2.", receipt: true, flag: false,
           risk: [("union", [d(22), d(23)], false)], minutesAgo: 240),
      Spec(person: 2, text: "Any tips for a long weekend in Porto? Alex always knows the good places.",
           parts: [("recommendation", nil, nil, "quotable", false, "policy_precision")], body: nil, preview: nil, receipt: false, flag: nil,
           risk: [("first_ask", [], false), ("unconfirmed_device", [], false)], minutesAgo: 30,
           widen: ["person": "pe_PRIYAAAA", "intent": "recommendation", "contour": .null, "precision": "quotable", "was": "none", "once_ok": true]),
      Spec(person: 0, text: "Can Alex help me move a sofa on Saturday morning?",
           parts: [("other", nil, nil, "none", false, "other")], body: nil, preview: nil, receipt: true, flag: nil, risk: [], minutesAgo: 20),
    ]
    cards = specs.enumerated().map { i, s in
      let p = people[s.person]
      let ask: Value = ["text": .text(s.text), "owner_only": false, "lang": "en", "tz": "Europe/Lisbon"]
      let askSHA = try! Asker.askSHA256(ask)
      let at = ms - s.minutesAgo * 60_000
      let askID = "ak_DEMO\(i)AAAAAAAAAAA"
      let parse = signed("desk-llm-proxy", "parse", ["v": 1, "k": "parse", "ask_sha256": .text(askSHA),
                                                     "parse": ["asks": .array(s.parts.map { ["intent": .text($0.0), "range": $0.1.map { ["from": .text($0), "to": .text(s.parts[0].2!)] } ?? .null, "slot": .null, "topic": .null] }),
                                                               "about": "owner", "lang": "en"],
                                                     "translations": [], "model": "demo", "at": .int(at)])
      let flag: Value = s.flag.map { signed("day-signer", "flags", ["v": 1, "k": "flags", "person": .text(p.id), "from": .text(s.parts[0].1 ?? d(0)),
                                                                     "to": .text(s.parts[0].2 ?? d(0)), "flag": .bool($0), "export_seq": 1,
                                                                     "heads": .object(heads.mapValues { .text($0) }), "not_after": .int(ms + 7_200_000)]) } ?? .null
      let card: Value = [
        "v": 1, "k": "card", "id": .text("cd_DEMO\(i)AAAAAAAAAAA"), "ask": .text(askID), "channel": "link", "asker": .text(p.asker), "person": .text(p.id),
        "circle": .text(s.person == 1 ? "tc_WORKAAAA" : "tc_CLOSEAAA"),
        "question": ["ask": ask, "ask_sha256": .text(askSHA), "assertion": assertion(p, ask: ask, at: at)],
        "parse": parse,
        "parts": .array(s.parts.enumerated().map { n, x in
          ["n": .int(Int64(n)), "intent": .text(x.0), "range": x.1.map { ["from": .text($0), "to": .text(x.2!)] } ?? .null, "slot": .null,
           "precision": .text(x.3), "status": .text(x.4 ? "draft" : "no_draft"), "reason": x.5.map(Value.text) ?? .null, "rows": [], "quotes": []]
        }),
        "body": s.body.map { ["kind": "template", "text": .text($0), "lang": "en", "preview": .text(s.preview!), "preview_lang": "en"] } ?? .null,
        "flag": flag, "device": .text(p.confirmed ? "confirmed" : "pending"), "first": .bool(!s.receipt), "widen": s.widen ?? .null,
        "risk": .array(s.risk.map { ["code": .text($0.0), "dates": .array($0.1.map { .text($0) }), "blocking": .bool($0.2)] }),
        "ready": .bool(s.body != nil), "ready_reason": .text(s.body != nil ? "ready" : "no_draft"), "state": "open",
        "received_at": .int(at), "expires_at": .int(at + 7 * 86_400_000), "heads": .object(heads.mapValues { .text($0) }), "export_seq": 1,
      ]
      let receipt: Value = s.receipt ? signed("desk-gate", "receipt", ["v": 1, "k": "receipt", "ask": "ak_EARLIERAAAAAAAAA", "person": .text(p.id),
                                                                         "asker": .text(p.asker), "released_days": 2, "at": .int(ms - 9 * 86_400_000)]) : .null
      return [
        "card": signed("desk-core", "card", card), "card_sha256": .text(try! Bytes.dhash(card)), "check": .null,
        "previous": s.receipt ? ["ask": "ak_EARLIERAAAAAAAAA", "question": .text(s.person == 0 ? "Are you around on Sunday afternoon?" : "Are you in the office next week?"),
                                 "body": .text(s.person == 0 ? "Alex on Sunday: afternoon mostly free." : "Alex, next week: mostly free on 4 days, busy on 1."),
                                 "at": .int(ms - 9 * 86_400_000)] : .null,
        "receipt": receipt, "learned": i == 0 ? ["prefill": true, "ticked": true, "from": ["ak_EARLIERAAAAAAAAA"], "suggest_widen": .null,
                                                 "line": "Filled in from your last 3 answers to Dana"] : .null,
        "names": ["person": .text(p.name), "circle": .text(s.person == 1 ? "Work" : "Close friends")], "decided": .null,
        "refusal": ["text": "Alex can't answer this one.", "preview": "Alex can't answer this one."],
        "partial": .null,
      ]
    }
  }

  // MARK: the routes

  mutating func handle(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) throws -> Data {
    let b = body.flatMap { try? Value.parse(json: $0) } ?? .null
    let p = path.split(separator: "/").map(String.init)
    if Self.isPeers(path) { return try peersRoute(method, path, body: b) }
    switch (method, path) {
    case ("GET", "api/v1/circles/state"):
      return out(["genesis": "done", "host_path": "terminal", "fingerprint": .text(fingerprint), "short_fingerprint": .text(Genesis.shortFingerprint(fingerprint)),
                  "asker_host": .text(Self.host), "can_invite": true, "invite_refused": .null, "approver": "approver",
                  "title": "Circles", "text": "", "words": .object(Self.words)])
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
      let open = cards.filter { c in !dismissed.contains(c["card"]!["obj"]!["ask"]!.string!) }.map { c -> Value in
        let ask = c["card"]!["obj"]!["ask"]!.string!
        guard let state = decided[ask] else { return c }
        return c.setting("decided", ["state": .text(state), "slot_at": .int(Int64(day.timeIntervalSince1970 * 1000) + 1_200_000),
                                     "line": .text(state == "undone" ? "Taken back. Nothing went out." : "Goes out at the next delivery slot.")])
      }
      return out(["title": "Asks", "text": "", "empty": "No questions waiting. People you invite can ask your Suslik by their link.",
                  "words": .object(Self.words), "banner": .null, "cards": .array(open), "collapsed": [], "cursor": .null,
                  "updated": .int(Int64(day.timeIntervalSince1970))])
    case ("GET", "api/v1/asks/digest"):
      let ms = Int64(day.timeIntervalSince1970)
      return out(["title": "Today's digest", "text": "Three people asked since this morning.", "words": .object(Self.words), "at": .int(ms - 3600),
                  "next_at": .int(ms + 6 * 3600), "release_at": .null, "ready": [], "counts": ["ready": 2, "no_draft": 2, "held": 0, "expiring": 0],
                  "lines": [["id": "no_draft", "text": "2 questions need your own answer."]], "expiring": [], "questions": .array(questions), "marks": .array(marks),
                  "summary": .null])
    case ("POST", "api/v1/asks/decisions"):
      let s = try Envelope.Signed(wire: b)
      var results: [Value] = []
      for l in s.leaves where l.leaf["t"]?.string == "decision.sender" {
        let ask = l.leaf["ask"]?.string ?? ""
        decided[ask] = "queued"
        results.append(["ask": .text(ask), "state": "queued", "code": .null, "slot_at": .int(Int64(day.timeIntervalSince1970 * 1000) + 1_200_000),
                        "line": "Goes out at the next delivery slot."])
      }
      appendSigned(env: s.env, leaves: s.leaves, sig: s.sig)
      return out(["results": .array(results), "applied": applied, "words": .object(Self.words)])
    case ("POST", "api/v1/asks/dismiss"):
      for a in b["asks"]?.array ?? [] { if let s = a.string { dismissed.insert(s) } }
      return out(["dismissed": b["asks"] ?? [], "words": .object(Self.words)])
    case ("GET", "api/v1/trust-circles"):
      return out(circlesAnswer)
    case ("GET", "api/v1/askers"):
      return out(askersAnswer)
    case ("GET", "api/v1/circles-settings"):
      return out(settingsAnswer)
    case ("GET", "api/v1/approvers"):
      return out(["approvers": [], "rotation": .null, "counters": [:], "title": "Approving devices", "text": "", "words": .object(Self.words)])
    default: break
    }
    if p.count == 5, p[2] == "asks", p[4] == "undo", method == "POST" {
      decided[p[3]] = "undone"
      try take(b)
      return out(cards.first { $0["card"]!["obj"]!["ask"]!.string == p[3] } ?? [:])
    }
    if p.count == 5, p[2] == "asks", p[4] == "check" {
      if method == "POST" {
        let text = b["text"]?.string ?? ""
        checks[p[3]] = text
        return out(["state": "checking", "body": .text(text), "body_sha256": .text(try AskCard.textSHA(text)), "words": .object(Self.words)])
      }
      guard let text = checks[p[3]] else { return out(["state": "none", "words": .object(Self.words)]) }
      let v = signed("draft-check", "verdict", ["v": 1, "k": "verdict", "body_sha256": .text(try AskCard.textSHA(text)), "class": "proceed", "detail": "",
                                                "at": .int(Int64(day.timeIntervalSince1970 * 1000))])
      return out(["state": "done", "body_sha256": .text(try AskCard.textSHA(text)), "verdict": v, "words": .object(Self.words)])
    }
    if p.count == 6, p[3] == "people", p[5] == "preview" {
      let c = cards[0]["card"]!["obj"]!.setting("ask", "preview").setting("person", .text(p[4]))
      return out(["card": signed("desk-core", "card", c), "card_sha256": .text(try Bytes.dhash(c)), "title": "Preview", "text": "Nothing was sent.",
                  "words": .object(Self.words)])
    }
    if method != "GET" {
      // every other signed change: appended as it came
      try take(b)
      if path.hasPrefix("api/v1/askers/invites") { return out(["asker": b["leaves"]?.array?.first?["leaf"]?["body"]?["asker"] ?? .null, "host": .text(Self.host),
                                                               "fingerprint": .text(fingerprint), "expires_at": 0, "applied": applied]) }
      return out(["applied": applied, "words": .object(Self.words)])
    }
    throw GatewayError(status: 404, message: "Not found")
  }

  mutating func take(_ b: Value) throws {
    guard b["env"] != nil else { return }
    let s = try Envelope.Signed(wire: b)
    for (h, row) in b["content"]?.object ?? [:] {
      if let r = try? DCBOR.encode(row), Bytes.hex(Bytes.sha256(r)) == h { content[h] = r }
    }
    appendSigned(env: s.env, leaves: s.leaves, sig: s.sig)
  }

  var applied: Value { ["records": [], "heads": .object(heads.mapValues { .text($0) }), "marks": .array(marks)] }

  var marks: [Value] {
    ["desk-gate", "desk-export"].map { r in
      signed(r, "mark", ["v": 1, "k": "mark", "reader": .text(r),
                         "seqs": .object(Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, Value.int(Int64(records[$0]!.count))) })),
                         "heads": .object(heads.mapValues { .text($0) }), "at": .int(Int64(day.timeIntervalSince1970 * 1000))])
    }
  }

  /// One calendar question in the digest, sealed to the audit key, signed by the day signer.
  var questions: [Value] {
    let plain: Value = ["v": 1, "kind": "calendar", "text": "Is \"Family\" your calendar? It has 14 events in the next month.",
                        "detail": "Shared with 2 people.",
                        "answers": [["id": "mine", "label": "Mine", "change": ["chain": "changes", "op": "calendar.classify", "obj": "calendar:cal_FAMILY",
                                                                                "body": ["calendar": "cal_FAMILY", "class": "mine"]]],
                                    ["id": "shared", "label": "Shared", "change": ["chain": "changes", "op": "calendar.classify", "obj": "calendar:cal_FAMILY",
                                                                                    "body": ["calendar": "cal_FAMILY", "class": "shared"]]],
                                    ["id": "not_mine", "label": "Not mine", "change": ["chain": "changes", "op": "calendar.classify", "obj": "calendar:cal_FAMILY",
                                                                                        "body": ["calendar": "cal_FAMILY", "class": "not_mine"]]]]]
    guard version("changes", "calendar:cal_FAMILY") == 0,
      let sealed = try? Seal.seal(to: Seal.publicKey(seed: Self.auditSeed), purpose: "digest", DCBOR.encode(plain)) else { return [] }
    let obj: Value = ["v": 1, "k": "digest", "id": "dq_FAMILY", "kind": "calendar", "seq": 1,
                      "sealed_sha256": .text(Bytes.hex(Bytes.sha256((try? Bytes.unb64u(sealed)) ?? Data())))]
    return [["id": "dq_FAMILY", "from": "day-signer", "item": signed("day-signer", "digest", obj), "sealed": .text(sealed)]]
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
                                    "line": .text(i == 0 ? "23 unedited sends in a row: switching it on is recommended" : "\([23, 7, 4, 0, 0][i]) of the recommended 20 unedited sends in a row")]
                                 }), "names": [:]]) }
    return ["title": "Circles", "text": "Who may ask your Suslik, and what each circle can learn.", "empty": "No circles yet.", "words": .object(Self.words),
            "circles": .array(list),
            "intents": [["id": "availability", "precisions": ["none", "free_busy_day", "free_busy_travel_day", "segments"]],
                        ["id": "whereabouts", "precisions": ["none", "country", "city"]],
                        ["id": "plans", "precisions": ["none", "free_busy_day", "free_busy_travel_day", "segments"]],
                        ["id": "meeting_request", "precisions": ["none", "free_busy_day", "free_busy_travel_day", "segments"]],
                        ["id": "recommendation", "precisions": ["none", "quotable"]], ["id": "preference", "precisions": ["none", "quotable"]],
                        ["id": "status", "precisions": ["none", "quotable"]]],
            "presets": [["id": "p1", "policy": ["contours": [], "intents": ["availability": "free_busy_day"], "trip_lead_days": 3, "quotes_auto": false],
                         "line": "Only whether you are free, by day"]],
            "contours": [["id": "ct_ts5v4nby", "never_out": false, "quotable_ok": true], ["id": "ct_hq4m7xke", "never_out": true, "quotable_ok": false],
                         ["id": "ct_wk6t3jcz", "never_out": false, "quotable_ok": false]],
            "versions": [:]]
  }

  var askersAnswer: Value {
    ["title": "People who can ask", "text": "", "empty": "Nobody can ask yet. Invite someone from their page.", "words": .object(Self.words),
     "host": .text(Self.host), "can_invite": true, "invite_refused": .null,
     "people": .array(people.map { p in
       ["id": .text(p.id), "circle": .null, "registry_id": .null, "names": ["person": .text(p.name)], "widenings": [],
        "invites": [["asker": .text(p.asker), "state": "used", "expires_at": 0, "line": "Opened and used"]],
        "devices": [["asker": .text(p.asker), "cred_sha256": .text(credHash(p)), "cred_pub": .text(Bytes.b64u(p.cred.publicKey.x963Representation)),
                     "state": .text(p.confirmed ? "confirmed" : "pending"), "registered_at": .int(Int64(day.timeIntervalSince1970 * 1000) - 86_400_000 * 3),
                     "line": .text(p.confirmed ? "Confirmed" : "Waiting for the code they see")]],
        "budgets": .null, "held": false,
        "summary": ["released_days": .int(p.confirmed ? 12 : 0), "released_trips": 0, "line": .text(p.confirmed ? "Told about 12 days so far" : "Told nothing yet")]]
     })]
  }

  var settingsAnswer: Value {
    ["title": "Circles settings", "text": "", "words": .object(Self.words), "owner_name": ["value": "Alex"], "digest": ["times": ["09:00", "19:00"]],
     "quiet": ["from": "22:00", "to": "08:00"], "delivery": "slots", "send_now_line": "Send now shows when you answered.", "urgent": ["tc_CLOSEAAA"],
     "wording": [], "calendars": [["id": "cal_MAIN", "class": "mine", "line": "Personal: yours"], ["id": "cal_FAMILY", "class": .null, "line": "Family: not sorted yet"]],
     "segments": ["tz": "Europe/Lisbon", "days": []], "trips": [], "budgets": [:],
     "asker_host": ["name": .text(Self.host), "can_set": false, "line": "Set on your server"],
     "auto_explainer": ["title": "Automatic answers", "text": "An automatic answer shows the asker it was automatic, so one that waits for you tells them something stopped it."]]
  }

  func out(_ v: Value) -> Data { v.jsonData }

  /// The server's words for these screens, as an English server writes them.
  static let words: [String: Value] = [
    "send": "Send", "sendReady": "Send {n} ready", "edit": "Edit", "deny": "Deny", "remember": "Remember", "more": "More", "politeNo": "Send a polite no",
    "later": "Later", "undo": "Take back", "adjust": "Adjust", "addSentence": "Add a sentence", "writeOwn": "Write your own answer",
    "draftAbove": "The draft, for reference", "sendPartsICan": "Send the parts I can answer", "sendAtPrecisionOnce": "Send at this detail once",
    "dismissNoDraft": "Dismiss the ones without a draft", "releaseHold": "Release hold", "revoke": "Revoke", "review": "Review", "noAi": "No AI reads this",
    "checking": "Checking…", "checkFailed": "Could not check. Try again.", "held": "Held: check it again before it goes", "confirmHeld": "Send anyway",
    "noOverlap": "No overlap with your notes found", "touches": "Touches: {contours}", "namesSomeone": "Names someone else",
    "willSendOnline": "Will send when you are online", "decideAgain": "Decide again", "askChanged": "This ask changed",
    "expiresTomorrow": "Expires tomorrow", "answerSeenOn": "{person} sees 'No answer' on {date}", "askerWillSee": "{person} will see this",
    "sendNow": "Send now", "seenAll": "Seen all", "isThisYourCalendar": "Is this your calendar?", "isThisATrip": "Is this a trip?", "mine": "Mine",
    "shared": "Shared", "notMine": "Not mine", "invite": "Invite", "inviteNew": "Invite someone new", "canAsk": "Can ask my Suslik", "sendAgain": "Send again",
    "link": "Link", "qr": "QR code", "typeCode": "Type the code they see", "confirmDevice": "Confirm their device", "cannotConfirm": "This device can't confirm",
    "reinviteAll": "Re-invite everyone", "circle": "Circle", "noCircle": "No circle", "members": "Members", "policy": "What they can learn",
    "whatTheyCanAsk": "What they can ask", "whereFrom": "Where answers may come from", "presets": "Start from", "urgent": "Ask me at once",
    "budgets": "Limits", "widenings": "Remembered for this person", "preview": "Try a question", "previewAsk": "What would {person} get for…?",
    "previewNothingSent": "Nothing is sent and nothing counts.", "approvers": "Approving devices", "addDevice": "Add a device",
    "removeDevice": "Remove", "recoveryCode": "Recovery code", "newRecoveryCode": "New recovery code", "cancelRotation": "Cancel",
    "displayName": "Your name for askers", "digestTimes": "Digest times", "quietHours": "Quiet hours", "delivery": "Delivery", "wording": "Wording",
    "calendars": "Calendars", "segments": "Mornings, afternoons and evenings", "trips": "Trips", "tripLeadDays": "Trips shown from",
    "askerHost": "Asker page address", "autoSwitch": "Answer automatically", "autoRecommended": "Recommended", "learnedFrom": "Learned from your answers",
    "dailySummary": "Sent automatically today", "save": "Save", "cancel": "Cancel", "confirm": "Confirm", "done": "Done",
    "needsServer": "This needs your server. Try again when you are online.", "offline": "Offline", "unverified": "Unverified",
    "people": "People who can ask", "newCircle": "New circle", "deleteCircle": "Delete circle", "name": "Name", "history": "Questions and answers",
    "devices": "Devices", "circlesSettings": "Circles", "digest": "Digest", "asks": "Asks", "ready": "Ready to send", "noDraft": "Needs your answer",
    "previous": "Last time", "translation": "Machine translation", "recipient": "To {person}", "whatTheySee": "What {person} sees",
    "inYourLanguage": "In your language", "recover": "Recover with the code", "scan": "Scan", "delete": "Delete",
    "recoveryShown": "Write this code down and keep it safe. It is shown only once.",
    "recoveryTypeBack": "Type the code back to show you wrote it down",
  ]
}

extension DemoBackend {
  func circlesData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) throws -> Data {
    try account.circles.handle(method, path, query: query, body: body)
  }

  /// Whether [path] is one of the circles owner routes the demo answers.
  nonisolated static func isCircles(_ path: String) -> Bool {
    ["api/v1/circles", "api/v1/asks", "api/v1/trust-circles", "api/v1/askers", "api/v1/circles-settings", "api/v1/approvers", "api/v1/logs", "api/v1/peers"]
      .contains { path == $0 || path.hasPrefix($0 + "/") }
  }
}
