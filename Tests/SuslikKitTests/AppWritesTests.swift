import CirclesCore
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: circles.edit
// feature: askers.confirm
// feature: askers.revoke
// Every signed write the app can make, in one list, each made by the app's own code and taken (or refused, where it must
// be) as desk-core's routes take it (DemoRoutes). A function that signs and is not in the list fails `everyWriteIsListed`.
// With APP_WRITES_DIR set the same list is written there as a file that the real server replays. Every name, key and
// question is invented.

/// A server with nothing on it but its components' keys: it takes the app's own genesis, then answers as the demo does,
/// and writes down each write exactly as the app handed it over.
final class AppWritesServer: SectionsBackend, @unchecked Sendable {
  struct Label: Sendable {
    var name: String, screen: String, expect = "taken", copied: String? = nil, more: [String: Value] = [:]
  }
  private struct State: Sendable {
    var demo: DemoCircles
    var clock: Int64 = 1_830_000_000_000
    var steps: [Value] = []
    var labels: [Label] = []
    var action = "", screen = "", gate = ["taken"]
    var genesis = "waiting"
    var down = false
    var opened: [(asker: String, key: P256.Signing.PrivateKey, at: Int64)] = []
    var questions: [Value] = []
    var wrong: [String] = []
    var lastDirect: Value?
    var last: (outcome: String, body: Value, method: String, path: String)?
    /// The real server's answers to every GET, from a later round on.
    var answers: [String: Value] = [:]
    var queued: Set<String> = []
  }
  private let state: Mutex<State>
  private let contours = DemoBackend(wordDelay: 0)
  let secret = Data((0..<16).map { UInt8(0x21 + $0) })
  let components: [String: P256.Signing.PrivateKey]

  init() {
    var d = DemoCircles(lang: "en")
    components = d.keys
    d.records = d.records.mapValues { _ in [] }
    d.content = [:]; d.people = []; d.cards = []; d.approverStates = []; d.recoveryBlob = nil; d.deviceFiles = [:]
    var s = State(demo: d)
    s.demo.clock = s.clock
    state = Mutex(s)
  }

  /// The server as the file of the rounds before this one left it: [out] is what the real one answers now.
  init(file: Value, out: Value) throws {
    let answers = out["answers"]?.object ?? [:], logs = answers["GET /api/v1/logs"] ?? .null
    components = try (file["components"]?.object ?? [:]).mapValues { try P256.Signing.PrivateKey(rawRepresentation: try Bytes.unhex($0.string ?? "")) }
    var d = DemoCircles(lang: "en")
    d.keys = components
    d.genesis = try Bytes.unb64u(logs["genesis"]?.string ?? "")
    d.records = try (logs["records"]?.object ?? [:]).mapValues { try ($0.array ?? []).map { try Bytes.unb64u($0.string ?? "") } }
    d.content = try (logs["content"]?.object ?? [:]).mapValues { try Bytes.unb64u($0.string ?? "") }
    d.people = []; d.cards = []; d.approverStates = []; d.recoveryBlob = nil
    // the devices' keys and the wraps, which the server keeps beside the chain, by the hashes the chain names
    let devices = answers["GET /api/v1/approvers/audit-keys"] ?? .null
    d.deviceFiles = Dictionary(uniqueKeysWithValues: (devices["agree_pubs"]?.object ?? [:]).values.compactMap { v in v.string.flatMap(DeviceKeys.sha).map { ($0, v) } })
    for g in devices["generations"]?.array ?? [] { if let sha = g["wraps_sha256"]?.string, g["wraps"]?.object != nil { d.deviceFiles[sha] = g["wraps"] } }
    d.auditPub = devices["audit_pub"]?.string ?? d.auditPub
    var s = State(demo: d)
    s.genesis = "done"
    s.steps = file["steps"]?.array ?? []
    s.clock = max(out["now"]?.int ?? 0, s.steps.last.flatMap { ($0["at"] ?? $0["sent"])?.int } ?? 0) + 60_000
    s.demo.day = Date(timeIntervalSince1970: Double(s.clock) / 1000)
    s.demo.clock = s.clock
    s.answers = answers
    state = Mutex(s)
  }

  var clock: Int64 { state.withLock { $0.clock } }
  var steps: [Value] { state.withLock { $0.steps } }
  var wrong: [String] { state.withLock { $0.wrong } }
  var last: (outcome: String, body: Value, method: String, path: String)? { state.withLock { $0.last } }
  /// The newest `heads.min` the app posted to the asker page.
  var lastDirect: Value? { state.withLock { $0.lastDirect } }
  func down(_ on: Bool) { state.withLock { $0.down = on } }
  func tick(_ ms: Int64 = 60_000) {
    state.withLock { $0.clock += ms; $0.demo.clock = $0.clock; $0.demo.day = Date(timeIntervalSince1970: Double($0.clock) / 1000) }
  }
  /// He calls a contour something else in Memory, which signs nothing.
  func rename(_ contour: String, _ name: String) {
    state.withLock { s in for i in s.demo.memoryNames.indices where s.demo.memoryNames[i].id == contour { s.demo.memoryNames[i].name = name } }
  }
  func ask(_ q: [Value]) { state.withLock { $0.questions = q } }

  /// The next tap: the writes it sends to the gateway, in order, and what desk-gate says to its own copies, in order ([gate]).
  func begin(_ action: String, _ screen: String, _ labels: [Label], gate: [String] = ["taken"]) {
    state.withLock { $0.labels = labels; $0.action = action; $0.screen = screen; $0.gate = gate; $0.last = nil }
  }
  func end() { state.withLock { s in s.wrong += s.labels.map { "\($0.name): the app sent nothing" }; s.labels = [] } }
  /// What the server must show after the last write of the app's to the gateway.
  func after(_ v: Value) {
    state.withLock { s in
      if let i = s.steps.lastIndex(where: { $0["to"] == nil && $0["body"] != nil }) { s.steps[i] = s.steps[i].setting("after", v) }
    }
  }

  func opens(_ asker: String, _ token: String, _ key: P256.Signing.PrivateKey) {
    state.withLock { s in
      s.opened.append((asker, key, s.clock))
      s.steps.append(["world": "opens", "asker": .text(asker), "token": .text(token), "cred_key": .text(Bytes.hex(key.rawRepresentation)), "at": .int(s.clock)])
    }
  }
  func world(_ kind: String, _ o: [String: Value]) {
    state.withLock { s in s.steps.append(.object(o.merging(["world": .text(kind), "at": .int(s.clock)]) { $1 })) }
  }
  func asks(_ ask: String, _ asker: String, _ key: P256.Signing.PrivateKey, _ text: String, _ parse: [Value]) {
    world("asks", ["ask": .text(ask), "asker": .text(asker), "cred_key": .text(Bytes.hex(key.rawRepresentation)), "text": .text(text),
                   "owner_only": false, "lang": "en", "tz": "UTC", "parse": .array(parse), "card": .null])
  }

  func signed(_ component: String, _ kind: String, _ obj: Value) -> Value {
    let sig = Bytes.b64u(try! components[component]!.signature(for: ComponentSig.message(component: component, kind: kind, obj: obj)).rawRepresentation)
    return ["obj": obj, "sig": .text(sig), "by": .text(component)]
  }

  /// [n] as the file names a write: the same action's second one gets a number.
  private static func unique(_ n: String, _ steps: [Value]) -> String {
    let used = Set(steps.compactMap { $0["name"]?.string })
    return used.contains(n) ? (2...).lazy.map { "\(n) (\($0))" }.first { !used.contains($0) }! : n
  }

  private static func write(_ s: inout State, _ l: Label, _ method: String, _ path: String, _ body: Value, gate: Bool = false) {
    var o: [String: Value] = ["name": .text(unique(l.name, s.steps)), "screen": .text(l.screen), "method": .text(method), "path": .text("/" + path), "body": body,
                              "sent": .int(s.clock), "expect": .text(l.expect)]
    if gate { o["to"] = "gate" }
    if let c = l.copied { o["copied_from"] = .text(c) }
    o.merge(l.more) { $1 }
    s.steps.append(.object(o))
  }

  /// The direct path to the asker page, as the app hands it over (CirclesDirect adds the route).
  @Sendable func direct(_ host: String, _ body: Data) async -> DirectAnswer {
    let v = (try? Value.parse(json: body)) ?? .null
    state.withLock { s in
      let heads = v["env"]?["op"]?.string == "heads.min"
      if heads { s.lastDirect = v }
      Self.write(&s, Label(name: "\(s.action): \(heads ? "the newest heads, " : "")to the asker page", screen: s.screen,
                              expect: heads ? "taken" : s.gate.count > 1 ? s.gate.removeFirst() : s.gate[0]),
                 "POST", "v1/narrow", v, gate: true)
    }
    return .confirmed
  }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    if path.hasPrefix("api/v1/contours") || path.hasPrefix("api/v1/statements") {
      return try await contours.sectionsData(method, path, query: query, body: body)
    }
    let r = state.withLock { s in Result { try self.answer(&s, method, path, query, body) } }
    return try r.get()
  }

  private func answer(_ s: inout State, _ method: String, _ path: String, _ query: [URLQueryItem], _ body: Data?) throws -> Data {
    if s.down { throw GatewayError(status: 0, message: "offline", urlCode: .notConnectedToInternet) }
    let b = body.flatMap { try? Value.parse(json: $0) } ?? .null
    if method == "GET" {
      if !s.answers.isEmpty, !path.hasSuffix("/logs"), !path.contains("/pending"), !path.hasSuffix("/audit-keys") {
        guard let v = s.answers["GET /" + path], v["refused"] == nil else { throw GatewayError(status: 404, message: "Not found") }
        return v.jsonData
      }
      switch path {
      case "api/v1/circles/genesis": return genesis(&s).jsonData
      case "api/v1/circles/state" where s.genesis != "done":
        return s.demo.page("state", ["genesis": "none", "host_path": "terminal", "asker_host": .text(DemoCircles.host)]).jsonData
      case "api/v1/askers": return askers(s).jsonData
      case "api/v1/asks/digest": return s.demo.page("digest", ["ready": [], "lines": [], "expiring": [], "questions": .array(s.questions)]).jsonData
      default: return try s.demo.handle(method, path, query: query, body: body)
      }
    }
    guard !s.labels.isEmpty else {
      s.wrong.append("\(s.action): a write nobody named, \(method) \(path)")
      throw GatewayError(status: 500, message: "nobody named this write")
    }
    let l = s.labels.removeFirst()
    Self.write(&s, l, method, path, b)
    var outcome = "taken"
    defer {
      s.last = (outcome, b, method, path)
      if outcome != l.expect { s.wrong.append("\(l.name): \(outcome), should be \(l.expect)") }
    }
    do {
      if path == "api/v1/circles/genesis" {
        guard let bundle = b["bundle"], Genesis.macOK(secret, bundle) else { throw DemoRoutes.refuse(400, "bad_bundle", "the bundle") }
        s.demo.genesis = try DCBOR.encode(bundle)
        s.demo.recoveryBlob = b["blob"]?.string.flatMap { try? Bytes.unb64u($0) }
        s.demo.auditPub = bundle["audit_pub"]?.string ?? ""
        for v in (b["agree_pubs"]?.object ?? [:]).values { if let sha = v.string.flatMap(DeviceKeys.sha) { s.demo.deviceFiles[sha] = v } }
        s.genesis = "received"
        return genesis(&s).jsonData
      }
      if let no = refusal(s, method, path, b) {
        // refused though it should be taken: said in `wrong`, and the recording goes on as if it had been, as the replay does
        guard l.expect == "taken", b["env"] != nil else { throw no }
        outcome = "refused:\(Self.code(no))"
        try s.demo.take(b)
        return Value.object(["applied": s.demo.applied, "words": .object(s.demo.words), "host": .text(DemoCircles.host)]).jsonData
      }
      // until its slot an answer can be taken back, twice too (the second undo is recorded); what the card is comes from the real server, so the demo has none
      if let u = leaves(b).first(where: { $0["op"]?.string == "asks.undo" })?["body"]?["ask"]?.string, !s.queued.contains(u) {
        throw DemoRoutes.refuse(422, "too_late", "the answer has gone")
      }
      for l in leaves(b) where l["t"]?.string == "decision.sender" { s.queued.insert(l["ask"]?.string ?? "") }
      if path.hasSuffix("/preview") { return Data("{}".utf8) }
      return try s.demo.handle(method, path, query: query, body: body)
    } catch let e as GatewayError {
      outcome = "refused:\(Self.code(e))"
      throw e
    }
  }

  private func leaves(_ b: Value) -> [Value] { (b["leaves"]?.array ?? []).compactMap { $0["leaf"] } }

  private static func code(_ e: GatewayError) -> String { e.body.flatMap { try? Value.parse(json: $0) }?["code"]?.string ?? e.message }

  private func refusal(_ s: State, _ method: String, _ path: String, _ b: Value) -> GatewayError? {
    guard let env = b["env"], let key = env["key"]?.string, let signed = try? Envelope.Signed(wire: b) else { return nil }
    let leaves = signed.leaves.map(\.leaf)
    let gone = (s.demo.records["approvers"] ?? []).contains {
      let l = (try? DCBOR.decode($0))?["leaf"]
      return l?["op"]?.string == "approver.revoke" && l?["body"]?["key"]?.string == key
    }
    if gone { return DemoRoutes.refuse(403, "not_approver", "not signed by a valid approver") }
    let d = s.demo
    if let no = DemoRoutes.refusal(method, path, b, version: { d.version($0, $1) }, known: { d.content[$0] != nil },
                                    heads: (d.heads, d.records.mapValues(\.count))) { return no }
    if leaves.contains(where: { $0["chain"]?.string == "approvers" }), let ts = env["ts"]?.int, ts > s.clock + 2000 || ts < s.clock - 30_000 {
      return DemoRoutes.refuse(422, "clock", "check this device's time", ["server_time": .int(s.clock)])
    }
    return nil
  }

  private func genesis(_ s: inout State) -> Value {
    let comps: Value = .object(components.mapValues { .text(Keys.pub($0.publicKey)) })
    let mac = HMAC<SHA256>.authenticationCode(for: Data("suslik-components-v1".utf8) + (try! DCBOR.encode(comps)), using: SymmetricKey(data: secret))
    let now = s.genesis
    // the owner reads the number in the terminal and confirms: the next read finds it done
    if s.genesis == "received" { s.genesis = "done" }
    let fp: Value = now == "waiting" ? .null : .text(s.demo.fingerprint)
    return s.demo.page("genesis", ["state": .text(now), "form": 2, "path": "terminal", "session": "enrol-1", "components": comps, "components_mac": .text(Bytes.b64u(Data(mac))),
                                   "tofu_secret": .null, "fingerprint": fp, "expires_at": .null])
  }

  /// Everyone the chains name, with the devices that registered.
  private func askers(_ s: State) -> Value {
    func bodies(_ chain: String, _ op: String) -> [Value] {
      (s.demo.records[chain] ?? []).compactMap { try? DCBOR.decode($0)["leaf"] }.filter { $0["op"]?.string == op }.compactMap { $0["body"] }
    }
    let invites = bodies("askers", "asker.invite")
    var people: [Value] = []
    for p in bodies("changes", "person.name").compactMap({ $0["person"]?.string }) {
      let asker = invites.last { $0["person"]?.string == p }?["asker"]?.string
      let devices = s.opened.filter { $0.asker == asker }.map { o -> Value in
        let pub = Keys.pub(o.key.publicKey)
        return ["asker": .text(o.asker), "cred_sha256": .text((try? Asker.credentialHash(pub)) ?? ""), "cred_pub": .text(pub), "state": "registered",
                "registered_at": .int(o.at), "copied_at": .null, "line": .text(s.demo.say("line.device.registered"))]
      }
      people.append(["id": .text(p), "circle": .null, "registry_id": .null, "widenings": [], "budgets": .null, "held": false, "devices": .array(devices),
                     "invites": asker.map { [["asker": .text($0), "state": "not_opened", "expires_at": 0, "opened_at": .null, "line": ""]] } ?? []])
    }
    return s.demo.page("askers", ["host": .text(DemoCircles.host), "can_invite": true, "invite_refused": .null, "people": .array(people)])
  }
}

extension Genesis {
  static func macOK(_ secret: Data, _ bundle: Value) -> Bool { (try? mac(secret: secret, bundle: bundle)).map { bundle["hmac"]?.string == $0 } ?? false }
}

enum AppWrites {
  /// "<f>:<op>" for a signed body's envelope and each change in it.
  static func signed(_ f: String, _ body: Value) -> Set<String> {
    guard let op = body["env"]?["op"]?.string else { return [] }
    return Set(([op] + (body["leaves"]?.array ?? []).compactMap { $0["leaf"]?["op"]?.string }).map { "\(f):\($0)" })
  }

  /// Every "<function>:<op>" the app's sources sign: an op beside a signing call, or in a change leaf a function makes;
  /// "<function>:" for one that signs an op it is given.
  static func inSources() throws -> Set<String> {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources")
    var out: Set<String> = []
    for dir in ["SuslikKit", "SuslikUI", "Suslik"] {
      let all = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
      for f in all where f.pathExtension == "swift" && !f.lastPathComponent.hasPrefix("Demo") {
        let src = try String(contentsOf: f, encoding: .utf8)
        guard src.contains("changeLeaf(") || src.contains("leaf(\"") || src.contains("(op:") else { continue }
        var name = "", body = ""
        func close() {
          let ops = body.matches(of: /(?:leaf\("\w+", |changeLeaf\(chain: [^,]+, op: |sign\w*\(op: |signedKeyChange\()"([\w.]+)"/).map { String($0.1) }
          out.formUnion(ops.map { "\(name):\($0)" })
          if ops.isEmpty, body.contains(/\bsign\w*\(op:/) { out.insert("\(name):") }
        }
        for line in src.split(separator: "\n", omittingEmptySubsequences: false) {
          if let m = line.firstMatch(of: /^ {0,4}(?:[@\w()]+ )*func (\w+)/) { close(); name = String(m.1); body = "" } else { body += line + "\n" }
        }
        close()
      }
    }
    return out
  }
}

@MainActor final class AppWritesRecorder {
  let server: AppWritesServer
  /// What was signed here, as "<the app's function>:<op>" for each change it signed and for its envelope.
  private(set) var signedBy: Set<String> = []
  private(set) var numbered: [(n: UInt8, m: CirclesModel)] = []
  /// Kept beside the file for the next round, never in it.
  var keep: [String: Value] = [:]

  /// Whether the server offers automatic answers: their switches are then on screen. Off, as on a server that has none
  /// yet, they go in a file of their own, which needs no card and so ends with the first round.
  let auto: Bool

  init(auto: Bool) { server = AppWritesServer(); self.auto = auto }
  init(server: AppWritesServer, keep: [String: Value]) { self.server = server; self.keep = keep; auto = false }

  func device(_ n: UInt8) -> CirclesModel {
    let scalar = Bytes.hex(Bytes.sha256(Data("app-writes device \(n)".utf8)))
    let agree = Bytes.sha256(Data("app-writes device \(n), key agreement".utf8))
    let m = CirclesModel(backend: server, device: ApproverDevice(service: "app-writes-\(n)", demo: true, scalar: scalar, agree: agree))
    let server = server
    m.now = { server.clock }
    m.today = { When.ymd(Date(timeIntervalSince1970: Double(server.clock) / 1000)) }
    m.direct = { await server.direct($0, $1) }
    numbered.append((n, m))
    return m
  }

  /// One tap of his: [act] sends exactly the writes named, [name]'s first, then [then].
  /// [gate]: what desk-gate says to each copy of a narrowing, the last for any more. [gateway] false: the server is away, only that copy goes.
  func step(_ name: String, _ screen: String, by f: String, expect: String = "taken", copied: String? = nil, more: [String: Value] = [:], gate: [String] = ["taken"], gateway: Bool = true,
            then: [(name: String, expect: String)] = [], after: ((Value) -> Value?)? = nil, _ act: () async -> Void) async {
    server.begin(name, screen, gateway ? [.init(name: name, screen: screen, expect: expect, copied: copied, more: more)]
      + then.map { .init(name: $0.name, screen: screen, expect: $0.expect) } : [], gate: gate)
    server.down(!gateway)
    await act()
    await settle()
    server.down(false)
    server.end()
    if let l = server.last { signedBy.formUnion(AppWrites.signed(f, l.body)) }
    if let v = server.lastDirect { signedBy.formUnion(AppWrites.signed("afterChange", v)) }
    if let l = server.last, let v = after?(l.body) { server.after(v) }
    server.tick()
  }

  /// The direct path posts beside the gateway: the next tap waits until it has everything.
  func settle() async {
    for _ in 0..<400 {
      if numbered.allSatisfy({ $0.m.narrowings.items.allSatisfy { !$0.took.isEmpty } }) { return }
      try? await Task.sleep(for: .milliseconds(5))
    }
  }

  /// A digest question as the day signer or the export writes one: sealed to the audit key in force.
  func question(_ from: String, _ plain: Value, seq: Int64, _ m: CirclesModel) -> Value {
    let sealed = try! Seal.seal(to: m.ledger.state!.auditPub(now: m.now()), purpose: "digest", DCBOR.encode(plain))
    let id = String(try! Bytes.dhash(plain).prefix(32))
    return ["id": .text(id), "from": .text(from), "sealed": .text(sealed),
            "item": server.signed(from, "digest", ["v": 1, "k": "digest", "id": .text(id), "kind": plain["kind"]!, "seq": .int(seq),
                                                   "sealed_sha256": .text(Bytes.hex(Bytes.sha256(Data(sealed.utf8))))])]
  }

  func text(_ leaf: String, _ key: String) -> String {
    (server.last?.body["leaves"]?.array ?? []).compactMap { $0["leaf"] }.first { $0["op"]?.string == leaf }?["body"]?[key]?.string ?? ""
  }

  /// A circle's choice as the form makes it: each kind at its level (a policy.set2, the one form the app signs).
  static func policy(_ levels: [String: Int]) -> CirclesLedger.Policy {
    CirclesLedger.Policy(Ticks.Choice(levels: levels.mapValues { .int(Int64($0)) }))
  }

  // MARK: round 1: from his first set-up to his calendar (AppWritesRounds.swift goes on from there)

  func firstRound() async throws {
    let m = device(1), settings = "Settings > Circles", people = "Settings > Circles > Anna Example"
    await m.loadState()
    // the first set-up
    let flow = GenesisFlow(model: m)
    flow.every = .milliseconds(1)
    await flow.start()
    await flow.takeCode(try TypedCode.encode(server.secret))
    guard case .recovery(let recovery) = flow.step else { throw ProtoError("no recovery code: \(flow.step)") }
    flow.wroteItDown()
    await step("First set-up: this device makes the keys", "Settings > Circles > Set up", by: "send") { _ = await flow.typedBack(recovery) }
    await flow.follow()
    keep["recovery"] = .text(recovery)

    // the two an answer can't be drafted without: his name and his home zone
    #expect(m.answerNeeds == [.name, .zone])
    await step("His name on the answers and his home time zone", "Settings > Circles", by: "setAnswerNeeds") { _ = await m.setAnswerNeeds(name: "Alex E.", zone: "Europe/Berlin") }
    await step("Change his name on the answers", "Settings > Circles > Your name for askers", by: "setAnswerNeeds") { _ = await m.setAnswerNeeds(name: "Alex") }
    await step("Change his home time zone", "Settings > Circles > Home time zone", by: "setAnswerNeeds") { _ = await m.setAnswerNeeds(zone: "UTC") }
    #expect(m.answerNeeds.isEmpty)

    // Memory > Contours
    let c = ContoursModel(backend: server)
    c.signing = m
    await c.load()
    await m.loadCircles()
    await step("The contours and their names signed for the first time", "Settings > Circles > Confirm all names", by: "confirmNames") {
      _ = await m.confirmNames(m.namesToConfirm)
    }
    let work = try #require(c.contour("ct_wk6t3jcz"))
    await step("Turn on 'never leaves' for a contour", "Memory > Contours > Work", by: "signContours") { await c.setFlag(work, "never_out", on: true) }
    server.rename(work.id, "Work and clients")
    await m.loadCircles()
    await step("Confirm the name of a contour renamed in Memory", "Settings > Circles > Confirm name", by: "confirmNames") { _ = await m.confirmNames(m.namesToConfirm) }
    #expect(m.contourName(work.id) == "Work and clients")
    await step("Save a statement about himself", "Memory > Contours > Statements", by: "markStatement") {
      _ = await c.saveStatement(id: nil, text: "I like long train trips", contours: ["ct_ts5v4nby"])
    }
    let fact = ContourItems.Item(ref: "edge:4f1c2a90-1d2e-4c3b-9a01-6b7c8d9e0f11", kind: "edge", sha256: "", text: "Alex likes long train trips", source: "Notes", at: nil,
                                 contours: [.init(id: "ct_ts5v4nby", name: "Tastes and plans", conf: nil, by: "owner")], why: "", whyText: "", notes: [], quote: nil)
    await step("Mark a fact as quotable", "Memory > Contours > Tastes and plans", by: "markQuote") { await c.answer(fact, .quote) }

    // people and circles
    await step("Add a person with no circle", "Settings > Circles > New person", by: "newPerson", after: { b in ["person_circle": [Self.id(b, "person"): .null]] }) {
      _ = await m.newPerson(name: "Anna Example", circle: nil)
    }
    let anna = text("person.name", "person")
    await step("Make a circle with a person in it", "Settings > Circles > New circle", by: "createCircle",
               after: { b in ["members": [Self.id(b, "circle"): [.text(anna)]]] }) {
      _ = await m.createCircle(name: "Friends", urgent: false, policy: Self.policy(["availability": 1, "whereabouts": 1]), members: [anna])
    }
    let friends = text("circle.name", "circle")
    await step("Make an empty circle", "Settings > Circles > New circle", by: "createCircle") {
      _ = await m.createCircle(name: "Work", urgent: true, policy: Self.policy(["availability": 1]), members: [])
    }
    let office = text("circle.name", "circle")
    await step("Add a person to a circle", "Settings > Circles > New person", by: "newPerson",
               after: { b in ["members": [friends: [.text(anna), .text(Self.id(b, "person"))]]] }) {
      _ = await m.newPerson(name: "Boris Sample", circle: friends)
    }
    let boris = text("person.name", "person")
    await step("Rename a circle", "Settings > Circles > Friends", by: "saveCircle") { await m.saveCircle(friends, name: "Close friends", urgent: nil, policy: nil, members: nil) }
    await step("Let a circle's questions through the quiet hours", "Settings > Circles > Close friends", by: "saveCircle") {
      await m.saveCircle(friends, name: nil, urgent: true, policy: nil, members: nil)
    }
    await step("Change what a circle may know", "Settings > Circles > Close friends", by: "saveCircle") {
      await m.saveCircle(friends, name: nil, urgent: nil, policy: Self.policy(["availability": 2, "whereabouts": 1]), members: nil)
    }
    await step("Take a person out of a circle's list", "Settings > Circles > Close friends", by: "saveCircle", after: { _ in ["members": [friends: [.text(anna)]]] }) {
      await m.saveCircle(friends, name: nil, urgent: nil, policy: nil, members: [anna])
    }
    await step("Change a circle's name, rules and people in one Save", "Settings > Circles > Close friends", by: "saveCircle",
               after: { _ in ["members": [friends: [.text(anna), .text(boris)]]] }) {
      await m.saveCircle(friends, name: "Friends", urgent: false, policy: Self.policy(["availability": 2]), members: [anna, boris])
    }
    await step("Move a person to another circle", people, by: "signMove",
               after: { _ in ["members": [friends: [.text(boris)], office: [.text(anna)]], "person_circle": [anna: .text(office)]] }) { await m.move(anna, to: office) }
    await step("Move a person out of every circle", people, by: "signMove", after: { _ in ["person_circle": [anna: .null]] }) { await m.move(anna, to: nil) }
    await step("Move a person into a circle", people, by: "signMove", after: { _ in ["person_circle": [anna: .text(friends)]] }) { await m.move(anna, to: friends) }

    // people ticked in a circle's own list while another one holds them: that one is signed without them in the same
    // envelope. The last of these puts them back, and every card of the later rounds is drafted after it.
    let both: [Value] = [.text(anna), .text(boris)]
    await step("Tick two people of another circle", "Settings > Circles > Work", by: "signMove",
               after: { _ in ["members": [friends: [], office: .array(both)], "person_circle": [anna: .text(office), boris: .text(office)]] }) {
      await m.saveCircle(office, name: nil, urgent: nil, policy: nil, members: [anna, boris])
    }
    var third = ""
    await step("Make a circle and tick a person of another circle for it", "Settings > Circles > New circle", by: "createCircle",
               then: [("The person ticked for the new circle leaves the other one", "taken")],
               after: { _ in ["members": [office: [.text(boris)], third: [.text(anna)]], "person_circle": [anna: .text(third)]] }) {
      third = await m.createCircle(name: "Chess club", urgent: false, policy: Self.policy(["availability": 1]), members: [anna]) ?? ""
    }
    await step("Tick people of two other circles and rename the circle in one Save", "Settings > Circles > Friends", by: "saveCircle",
               then: [("The people ticked leave the two circles they were in", "taken")],
               after: { _ in ["members": [friends: .array(both), office: [], third: []], "person_circle": [anna: .text(friends), boris: .text(friends)]] }) {
      await m.saveCircle(friends, name: "Friends and family", urgent: nil, policy: nil, members: [anna, boris])
    }
    // Blocked (a policy.set2 with the marker and nothing ticked), then unticked: a circle that shares nothing, unmarked
    var blocked = Self.policy(["availability": 1])
    blocked.blocked = true
    await step("Mark a circle Blocked", "Settings > Circles > Chess club", by: "saveCircle") {
      await m.saveCircle(third, name: nil, urgent: nil, policy: blocked, members: nil)
    }
    await step("Untick Blocked: the circle shares nothing", "Settings > Circles > Chess club", by: "saveCircle") {
      await m.saveCircle(third, name: nil, urgent: nil, policy: CirclesLedger.Policy(), members: nil)
    }
    await step("Delete a circle", "Settings > Circles > Chess club", by: "deleteCircle") { await m.deleteCircle(third) }
    if auto {
      await step("Let one kind of answer go by itself", "Settings > Circles > Friends", by: "setAuto") { await m.setAuto(friends, "availability", on: true) }
      await step("Stop that kind of answer going by itself", "Settings > Circles > Friends", by: "setAuto") { await m.setAuto(friends, "availability", on: false) }
    }

    // invites and their devices
    await step("Invite a person", people, by: "invite") { _ = await m.invite(anna) }
    let annaAsks = text("asker.invite", "asker")
    await step("Invite a person again", people, by: "invite") { _ = await m.invite(anna) }
    await step("Invite another person", "Settings > Circles > Boris Sample", by: "invite") { _ = await m.invite(boris) }
    let borisAsks = text("asker.invite", "asker")
    await m.loadAskers()
    await step("Invite everyone again", settings, by: "reinviteAll") { await m.reinviteAll() }
    let phone = P256.Signing.PrivateKey(), laptop = P256.Signing.PrivateKey(), other = P256.Signing.PrivateKey()
    try await confirm(m, annaAsks, phone, "Anna's phone", people)
    await step("Invite a person again, for their second device", people, by: "invite") { _ = await m.invite(anna) }
    try await confirm(m, annaAsks, laptop, "Anna's laptop", people)
    let phoneSHA = try Asker.credentialHash(Keys.pub(phone.publicKey))
    await step("Remove one device of a person", people, by: "revoke") { await m.revoke(asker: annaAsks, credSHA256: phoneSHA) }
    try await confirm(m, borisAsks, other, "Boris's phone", "Settings > Circles > Boris Sample")

    // the rest of Settings > Circles
    await step("Add a trip by hand", "Settings > Circles > Trips", by: "addTrip") {
      await m.addTrip(from: "2028-01-21", to: "2028-01-24", country: "Freedonia", city: "Example City", contours: [])
    }
    let family = Bytes.hex(Bytes.sha256(Data("family@example.test".utf8)))
    let classes: [Value] = ["mine", "shared", "not_mine"].map { k in
      ["id": .text(k), "label": .text(k), "change": ["chain": "changes", "op": "calendar.classify", "obj": .text("calendar:\(family)"),
                                                      "body": ["calendar": .text(family), "class": .text(k)]]]
    }
    let seen: Value = ["ev_ONE", "2027-12-20T09:00:00Z", .text(Bytes.hex(Bytes.sha256(Data("one".utf8))))]
    server.ask([
      question("day-signer", ["v": 1, "kind": "calendar", "text": "Is this your calendar? Family", "name": "Family", "detail": "14 upcoming events", "answers": .array(classes)], seq: 1, m),
      question("day-signer", ["v": 1, "kind": "seen", "text": "Calendar changes: 1", "detail": "", "answers": [
        ["id": "seen_all", "label": "Seen all", "change": ["chain": "changes", "op": "calendar.seen", "obj": "seen", "body": ["items": [seen]]]]],
        "entries": [["item": seen, "kind": "new", "label": "new", "date": "Tue 4 Jan", "time": "08:30", "title": "Team breakfast"]]], seq: 2, m),
      question("desk-export", ["v": 1, "kind": "lapsed", "text": .text("A quotable fact changed: \(fact.ref)"), "detail": "", "answers": [
        ["id": "withdraw", "label": "Revoke", "change": ["chain": "release", "op": "quote.mark", "obj": .text("quote:\(fact.ref)"),
                                                          "body": ["key": .text(fact.ref), "sha256": .null, "contours": [], "receivers": ["circles": [], "people": []]]]]]], seq: 1, m),
    ])
    await m.loadAsks()
    for (kind, answer, name) in [("calendar", "shared", "Say whose calendar this is"), ("seen", "seen_all", "Tap 'Seen all' under the calendar changes"),
                                 ("lapsed", "withdraw", "Take back a quotable mark that lapsed")] {
      let q = try #require(m.digestQuestions.first { $0.kind == kind }, "the app refused the \(kind) question")
      let a = try #require(q.answers.first { $0.id == answer })
      await step(name, "Asks > the digest", by: "answer") { await m.answer(q, a) }
    }
    await step("Change whose calendar this is", "Settings > Circles > Calendars", by: "classifyCalendar") { await m.classifyCalendar(family, "mine") }
    func remembered(_ name: String) async {
      await step(name, "none in this app", by: "signedWrite", copied: "the app offers no Remember yet; this makes one for it to take back") {
        let body: Value = ["person": .text(anna), "intent": "whereabouts", "contour": .null, "precision": "city", "from_ask": .null, "once": false, "void": false]
        await m.signedWrite(op: "policy.widen", leaves: [m.leaf("release", "policy.widen", "widen:\(anna):whereabouts", body)], path: "api/v1/circles/changes", target: "", reason: "")
      }
    }
    await remembered("Another app's 'Remember': a person may know more")
    await step("Tick a person who may know more: in the new circle that is taken back", "Settings > Circles > Work", by: "signMove",
               after: { _ in ["members": [friends: [.text(boris)], office: [.text(anna)]]] }) {
      await m.saveCircle(office, name: nil, urgent: nil, policy: nil, members: [anna])
    }
    #expect(m.ledger.widenings(anna).isEmpty)
    await step("Tick them back", "Settings > Circles > Friends", by: "signMove", after: { _ in ["members": [friends: .array(both), office: []]] }) {
      await m.saveCircle(friends, name: nil, urgent: nil, policy: nil, members: [anna, boris])
    }
    await remembered("Another app's 'Remember' once more")
    let widening = try #require(m.ledger.widenings(anna).first)
    await step("Take back what a person may know", people, by: "removeWidening") { await m.removeWidening(widening) }

    // another device, with this one's clock wrong at first
    let m2 = device(2)
    await m2.loadState()
    var code: String?
    await step("A new device offers its keys", "Settings > Circles > Approve on this device (the new device)", by: "offerThisDevice") { code = await m2.offerThisDevice() }
    let shown = try #require(code)
    let found = try #require(await m.takePending(code: shown))
    let right = m.now, server = server
    m.now = { server.clock - 600_000 }
    await step("Add the device with this device's clock 10 minutes slow", "Settings > Circles > Add a device", by: "addApprover", expect: "refused:clock",
               then: [("Add the device, signed again at the server's time", "taken")]) { _ = await m.addApprover(pub: found.pub, agreementPub: found.agree, name: "Alex's phone") }
    m.now = right
    await step("Send the new device its pins", "Settings > Circles > Add a device", by: "sendPins") { _ = await m.sendPins(secret: found.secret) }
    #expect(await m2.takePins(), "the new device takes its pins")

    // offline, and two devices at once
    server.down(true)
    await m.deleteCircle(office)
    server.down(false)
    server.tick(3_600_000)
    await step("Delete a circle offline, sent an hour later", "Settings > Circles > Work", by: "deleteCircle") { m.sendWaiting(); await m.queue.flush(server) }
    server.down(true)
    await m.saveCircle(friends, name: "Old friends", urgent: nil, policy: nil, members: nil)
    server.down(false)
    await step("The second device renames a circle", "Settings > Circles > Friends (the second device)", by: "saveCircle") {
      await m2.saveCircle(friends, name: "Friends", urgent: nil, policy: nil, members: nil)
    }
    await step("The first device's older name for the same circle arrives late", "Settings > Circles > Friends", by: "saveCircle", expect: "refused:stale") {
      m.sendWaiting()
      await m.queue.flush(server)
    }
    await m.loadLogs()
    let second = try #require(m2.device.keyID)
    // the server had it first, so desk-gate read the revocation from the chain before the copy came: there is nothing to add
    let known = ["refused:gate_unknown_key"]
    await step("Remove an approving device", "Settings > Circles > Devices", by: "removeApprover", gate: known) { await m.removeApprover(second) }
    await step("The removed device renames a circle before it knows", "Settings > Circles > Friends (the removed device)", by: "saveCircle", expect: "refused:not_approver") {
      await m2.saveCircle(friends, name: "Good friends", urgent: nil, policy: nil, members: nil)
    }

    // the recovery code
    let fresh = try #require(await m.newRecovery(current: recovery))
    let before = server.steps.count
    #expect(await m.rotate(fresh, typedBack: recovery) == .differs && server.steps.count == before, "nothing goes out before the new code is typed back")
    await step("Make a new recovery code", "Settings > Circles > New recovery code", by: "post") {
      let r = await m.rotate(fresh, typedBack: fresh.code)
      #expect(r == .done, "\(r)")
    }
    let waiting = try #require(m.ledger.state?.rotations.last).seq
    await step("Cancel the new recovery code", "Settings > Circles", by: "cancelRotation") { await m.cancelRotation(seq: waiting) }
    let m3 = device(3)
    await m3.loadState()
    var why: String? = "not run"
    await step("Recover on a new device with the recovery code", "Settings > Circles > Recover (the new device)", by: "recover") { why = await m3.recover(code: recovery) }
    #expect(why == nil, "recovered")
    await m.loadLogs()
    let found3 = try #require(m3.device.keyID)
    await step("Remove the recovered device while the server is away", "Settings > Circles > Devices", by: "removeApprover", gateway: false) { await m.removeApprover(found3) }
    await step("Remove the recovered device again, the server is back", "Settings > Circles > Devices", by: "removeApprover", gate: known) { await m.removeApprover(found3) }

    server.world("calendar", ["id": "mine@calendar.example", "name": "Mine", "busy": ["2028-02-02", "2028-02-11"], "until": "2028-06-01"])
    server.tick()

    keep["pin"] = m.device.pinnedFingerprint.map(Value.text) ?? .null
    keep["ids"] = ["anna": .text(anna), "boris": .text(boris), "friends": .text(friends), "annaAsks": .text(annaAsks), "borisAsks": .text(borisAsks)]
  }

  /// A change no screen of this app makes, as another app of his signs it: the envelope and its leaves are this app's
  /// own, only what the change says is written here.
  func elsewhere(_ m: CirclesModel, _ chain: String, _ op: String, _ obj: String, _ body: Value, content: [ContentRow] = []) async {
    let ctr = m.device.nextCounter(floor: m.counterFloor)
    guard let signer = try? m.device.signer(reason: ""),
      let signed = try? await Envelope.sign(env: Envelope.make(op: op, key: signer.keyID, ctr: ctr, heads: m.ledger.heads, ts: m.now()),
                                            leaves: [m.leaf(chain, op, obj, body)], signer: signer)
    else { return }
    let all = (signed.wire.object ?? [:]).merging(CirclesModel.content(content)) { $1 }
    _ = try? await server.sectionsData("POST", "api/v1/circles/changes", query: [], body: Value.object(all).jsonData)
    await m.loadLogs()
  }

  /// The token of the link this device made last for [asker] (it is in the link only).
  private func token(_ m: CirclesModel, _ asker: String) -> String {
    m.invites[asker]?.fragment?.split(separator: "&").first { $0.hasPrefix("t=") }.map { String($0.dropFirst(2)) } ?? ""
  }

  /// [key] registers on [asker]'s invite, the nonce goes out, the code he is read back is typed.
  private func confirm(_ m: CirclesModel, _ asker: String, _ key: P256.Signing.PrivateKey, _ what: String, _ screen: String) async throws {
    server.opens(asker, token(m, asker), key)
    server.tick()
    await m.loadAskers()
    let pub = Keys.pub(key.publicKey), sha = try Asker.credentialHash(pub)
    await step("Send the confirmation number to \(what)", screen, by: "sendNonce") { await m.sendNonce(asker: asker, credSHA256: sha) }
    let code = try Asker.confirmationCode(credPub: pub, askerID: asker, nonce: try #require(m.ledger.nonce(asker, cred: sha)))
    let writes = server.steps.count
    #expect(await m.confirmDevice(asker: asker, credSHA256: sha, credPub: pub, typed: String(format: "%06d", (Int(code)! + 1) % 1_000_000)) == false)
    #expect(server.steps.count == writes, "a wrong code signs nothing")
    await step("Confirm \(what)", screen, by: "confirmDevice") { _ = await m.confirmDevice(asker: asker, credSHA256: sha, credPub: pub, typed: code) }
    keep[what] = .text(Bytes.hex(key.rawRepresentation))
  }

  /// The first [key] a leaf of [body] names.
  static func id(_ body: Value, _ key: String) -> String { (body["leaves"]?.array ?? []).compactMap { $0["leaf"]?["body"]?[key]?.string }.first ?? "" }

  // MARK: what the app does not offer

  static let settingsLater = "Settings > Circles has no control for it yet; it comes with the settings that are still missing"
  static let peers = "Suslik-to-Suslik is phase 4: the apps have no screen for it"
  static let notOffered: [String: String] = [
    "settings.set": settingsLater, "wording.set": settingsLater, "budgets.set": settingsLater,
    "heads.accept": "after a restore only, no screen yet",
    "heads.min": "the app posts it to the asker page only, right after a change the server took",
    "person.registry": "people are the front desk's own records; the app links none to a registry",
    "parse.substitute": "Adjust is hidden until the server returns the new text to show first", "slot.accept": "Adjust is hidden until the server returns the new text to show first",
    "asker.peer": peers, "root.pin": peers, "peer.invite": peers, "peer.accept": peers, "peer.remove": peers, "peer.verify": peers, "peer.rejoin": peers, "peer.add": peers,
    "peer.ask": peers, "peer.revocation": peers,
    "asks.decide": "desk-core passes no receipt on, so the app calls no card ready and Send N ready is not on screen",
    "direct:asker.nonce": "desk-core hands the nonce to the asker page; the app sends it to the server only",
  ]

  static let switches = "this server has no automatic answers, so their switches are not on screen; apple-auto.json has them"
  static let otherFile = "it needs a card, and those are in apple.json"
  static let withCards = ["asks.decide1", "draft.check", "preview", "kind:template", "kind:owner", "kind:refusal", "hold.lift", "asker.suspend", "stop.all", "lift.stop",
                          "asks.undo", "direct:stop.all", "direct:asks.undo"]

  /// [commit] is the app's, [server] the server's whose answers are in the file.
  func file(commit: String, server of: String) -> Value {
    let more = auto ? Dictionary(uniqueKeysWithValues: Self.withCards.map { ($0, Self.otherFile) })
      : ["auto_switch.set": Self.switches, "direct:auto_switch.set": Self.switches]
    return ["v": 1, "app": "apple", "commit": .text(commit), "server": .text(of), "host": .text(DemoCircles.host), "secret": .text(Bytes.hex(server.secret)),
     "auto_answers": .bool(auto), "components": .object(server.components.mapValues { .text(Bytes.hex($0.rawRepresentation)) }),
     "not_offered": .object(Self.notOffered.merging(more) { $1 }.mapValues { .text($0) }), "steps": .array(server.steps)]
  }
}

@MainActor @Suite(.serialized) struct AppWritesTests {
  /// Every write up to his calendar, in order from his own first set-up: each is taken, or refused where it must be.
  @Test(arguments: [true, false]) func everyWriteIsTakenAsTheServerTakesIt(auto: Bool) async throws {
    let env = ProcessInfo.processInfo.environment
    let r = AppWritesRecorder(auto: auto)
    var thrown: (any Error)?
    do { try await r.firstRound() } catch { thrown = error }
    if let dir = env["APP_WRITES_DIR"].map(URL.init(fileURLWithPath:)) { try r.write(dir, env) }
    #expect(thrown == nil)
    #expect(r.server.wrong.isEmpty, "\(r.server.wrong.joined(separator: "\n"))")
    let writes = r.server.steps.filter { $0["world"] == nil }
    #expect(Set(writes.compactMap { $0["name"]?.string }).count == writes.count)
    #expect(r.signedBy.contains("setAuto:auto_switch.set") == auto)
    guard auto else { return }
    // and nothing the app signs is left out of the list: the rest of it needs cards, which the demo has
    let listed = r.signedBy.union(try await withCards())
    #expect(listed.count > 30)
    let missing = try AppWrites.inSources().subtracting(Self.passesOn).filter { w in
      if Self.leafMakers.contains(where: w.hasPrefix) { return !listed.contains { $0.hasSuffix(w.drop { $0 != ":" }) } }
      return !listed.contains { $0 == w || w.hasSuffix(":") && $0.hasPrefix(w) }
    }
    #expect(missing.isEmpty, "signed by the app and in no list here: \(missing.sorted())")
  }

  /// The signing machinery itself (it signs what it is given), and Remember's widening, which no button offers yet.
  static let passesOn: Set<String> = ["signedWrite:", "signed:", "signedAgain:", "madeAgain:", "signedKeyChange:", "widenLeaf:policy.widen"]
  /// They make a leaf for others, which sign it: any one of those in the list will do.
  static let leafMakers = ["contoursLeaf:", "membersLeaf:", "voidLeaf:", "policyLeaf:", "autoOffLeaves:"]

  /// The writes that answer a question, over the demo's cards: "<function>:<op>" for each, taken by the demo.
  private func withCards() async throws -> Set<String> {
    #expect(!CirclesModel.offersRemember, "Remember is offered: its widening belongs in this list")
    var out: Set<String> = []
    func tap(_ f: String, _ server: CirclesServer, _ m: CirclesModel, _ act: () async -> Void) async {
      let before = server.writes.count
      await act()
      let sent = server.writes.dropFirst(before)
      #expect(sent.count == 1 && m.notice?.bad != true, "\(f): \(sent.map(\.path)) \(m.notice?.text ?? "")")
      if let p = sent.first?.path, let b = server.body(p) { out.formUnion(AppWrites.signed(f, b)) }
    }
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let ready = m.readyCards, sofa = try #require(m.cards.first { $0.someDrafts }), held = try #require(m.cards.first { $0.readyCode == "suspended" })
    await tap("preview", server, m) { _ = await m.preview(held.person, text: "Is Alex free?", lang: "en", tz: "UTC") }
    await tap("releaseHold", server, m) { await m.releaseHold(sofa) }
    await tap("liftSuspension", server, m) { await m.liftSuspension(held) }
    await tap("checkOwnerBody", server, m) { _ = await m.checkOwnerBody(sofa, text: "Not this week.", lang: "en") }
    let verdict = try #require(await m.verdict(sofa, body: "Not this week."))
    await tap("sendOwner", server, m) { _ = await m.sendOwner(sofa, body: "Not this week.", verdict: verdict) }
    await tap("undo", server, m) { await m.undo(sofa) }
    await tap("sendReady", server, m) { _ = await m.sendReady(ready) }
    let server2 = CirclesServer(lang: "en"), m2 = await circlesModel(server2)
    await tap("send", server2, m2) { await m2.send(ready[0]) }
    let no = try #require(m2.proposal(sofa, .refusal))
    await tap("send", server2, m2) { _ = await m2.send(no, of: sofa) }
    await tap("setOwnerName", server2, m2) { await m2.setOwnerName("Alex", lang: "en") }
    await tap("setSetting", server2, m2) { await m2.setSetting("quiet", ["from": "22:00", "to": "08:00"]) }
    await tap("stopAll", server2, m2) { await m2.stopAll() }
    await tap("liftStops", server2, m2) { await m2.liftStops() }
    await m2.loadSettings()
    let found = try #require(m2.foundTrips.first)
    await tap("notRight", server2, m2) { _ = await m2.notRight(found) }
    // a device removed with the recovery code, kept by this one
    let server3 = CirclesServer(lang: "en")
    await server3.demo.show(.removal)
    let m3 = await circlesModel(server3), phone = try AuditKeysTests.key(m3, "Alex's iPhone")
    await tap("keepApprover", server3, m3) { await m3.keepApprover(phone) }
    return out
  }
}
