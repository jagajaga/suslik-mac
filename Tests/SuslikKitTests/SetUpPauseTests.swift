import CirclesCore
import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import SuslikKit

// feature: approvers.manage
// feature: approvers.recovery
// Writing the recovery code down takes as long as it takes: a pause of a quarter of an hour or of two hours at that step,
// with the app open or closed meanwhile, never costs him a second code: open, the app still has it in memory; closed, it
// asks for the one on his paper, as it never keeps it. The server here keeps desk-core's own limits
// (frontdesk/genesis.py): a login or a secret lasts 15 minutes, a bundle may be 10 minutes old.

@MainActor @Suite(.serialized) struct SetUpPauseTests {
  final class Server: SectionsBackend, @unchecked Sendable {
    struct State: Sendable {
      var clock: Int64 = 1_830_000_000_000
      var secret = Bytes.random(16), session = 1, until: Int64 = 0
      var standing = "waiting", fingerprint: String?
      var bundles: [Value] = [], blobs: [Data] = [], refused: [String] = []
      var loses = false
      var form: Int64? = 2
    }
    let app: Bool
    let components = Dictionary(uniqueKeysWithValues: ["desk-core", "desk-gate"].map { ($0, Keys.pub(P256.Signing.PrivateKey().publicKey)) })
    private let state = Mutex(State())
    init(app: Bool) { self.app = app; login() }

    var now: Int64 { state.withLock { $0.clock } }
    var bundles: [Value] { state.withLock { $0.bundles } }
    var blobs: [Data] { state.withLock { $0.blobs } }
    var refused: [String] { state.withLock { $0.refused } }
    var fingerprint: String? { state.withLock { $0.fingerprint } }
    func pass(_ minutes: Int64) { state.withLock { $0.clock += minutes * 60_000 } }
    /// Nobody confirmed the number in the terminal in time.
    func expire() { state.withLock { $0.standing = "expired" } }
    /// The form of the set-up this server takes; nil: one from before it said so.
    func takes(form: Int64?) { state.withLock { $0.form = form } }
    func losesTheNextAnswer() { state.withLock { $0.loses = true } }
    /// The login on the host, run (again): a new secret and 15 minutes. → its typed code.
    @discardableResult func login() -> String {
      state.withLock { s in
        s.secret = Bytes.random(16); s.session += 1; s.until = s.clock + 900_000; s.standing = "waiting"
        return (try? TypedCode.encode(s.secret)) ?? ""
      }
    }
    /// He confirms the number in the terminal.
    func confirm() { state.withLock { s in s.standing = "done"; s.fingerprint = s.bundles.last.flatMap { try? Genesis.fingerprint(DCBOR.encode($0)) } } }

    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      try state.withLock { s in
        if path == "api/v1/circles/state" {
          return Value.object(["genesis": .text(s.fingerprint == nil ? "none" : "done"), "fingerprint": s.fingerprint.map(Value.text) ?? .null]).jsonData
        }
        if path == "api/v1/logs", s.fingerprint != nil, let g = s.bundles.last {
          let none: Value = .object(Dictionary(uniqueKeysWithValues: Envelope.chains.map { ($0, .array([])) }))
          return Value.object(["genesis": .text(Bytes.b64u(try DCBOR.encode(g))), "records": none, "content": .object([:]), "marks": []]).jsonData
        }
        // no audit key was ever passed on: the genesis's is the only one
        if path == "api/v1/approvers/audit-keys" { return Value.object(["generations": .array([]), "agree_pubs": .object([:])]).jsonData }
        guard path == "api/v1/circles/genesis" else { throw GatewayError(status: 404, message: "Not found") }
        if s.fingerprint == nil, s.standing == "waiting", s.until <= s.clock {
          // the front desk makes a new secret by itself; a login on the host has to be run again
          if app { s.secret = Bytes.random(16); s.until = s.clock + 900_000 } else { s.standing = "expired" }
        }
        guard method == "POST" else { return answer(s).jsonData }
        let b = try Value.parse(json: body ?? Data())
        func refuse(_ status: Int, _ code: String, _ extra: [String: Value] = [:]) -> GatewayError {
          s.refused.append(code)
          return GatewayError(status: status, message: code, body: Value.object(extra.merging(["error": .text(code), "code": .text(code)]) { $1 }).jsonData)
        }
        if s.fingerprint != nil { throw refuse(409, "anchored") }
        if !app, s.standing != "waiting" || b["session"]?.string != "login-\(s.session)" { throw refuse(409, "no_session") }
        guard let bundle = b["bundle"], Genesis.macOK(s.secret, bundle) else { throw refuse(400, "bad_bundle") }
        let ts = bundle["ts"]?.int ?? 0
        guard ts >= s.clock - 600_000, ts <= s.clock + 120_000 else { throw refuse(422, "clock", ["server_time": .int(s.clock)]) }
        s.bundles.append(bundle)
        s.blobs.append((b["blob"]?.string).flatMap { try? Bytes.unb64u($0) } ?? Data())
        s.standing = app ? "done" : "received"
        if app { s.fingerprint = try Genesis.fingerprint(DCBOR.encode(bundle)) }
        if s.loses { s.loses = false; throw GatewayError(status: 0, message: "", urlCode: .networkConnectionLost) }
        return answer(s).jsonData
      }
    }

    private func answer(_ s: State) -> Value {
      let comps: Value = .object(components.mapValues { .text($0) })
      let mac = HMAC<SHA256>.authenticationCode(for: Data("suslik-components-v1".utf8) + (try! DCBOR.encode(comps)), using: SymmetricKey(data: s.secret))
      let out: Value = ["state": .text(s.standing), "path": .text(app ? "app" : "terminal"), "session": .text("login-\(s.session)"), "components": comps,
              "components_mac": app ? .null : .text(Bytes.b64u(Data(mac))), "tofu_secret": app ? .text(Bytes.b64u(s.secret)) : .null,
              "fingerprint": s.fingerprint.map(Value.text) ?? .null, "text": .text("login \(s.standing)")]
      return s.form.map { out.setting("form", .int($0)) } ?? out
    }
  }

  private func device() -> ApproverDevice { ApproverDevice(service: "pause", demo: true, scalar: SoftwareSigner().scalarHex) }

  /// The app, opened: a new model and a new sheet over what the device kept.
  private func open(_ server: Server, _ d: ApproverDevice) async -> (CirclesModel, GenesisFlow) {
    let m = CirclesModel(backend: server, device: d)
    m.now = { server.now }
    await m.loadState()
    let flow = GenesisFlow(model: m)
    flow.every = .milliseconds(1)
    await flow.start()
    return (m, flow)
  }

  /// The audit seeds [d] got from set-ups: a demo device always has the demo owner's beside them.
  private func made(_ d: ApproverDevice) -> [Data] { d.auditSeeds().filter { $0 != ApproverDevice.demoAuditSeed } }

  private func shown(_ flow: GenesisFlow) throws -> String {
    guard case .recovery(let code) = flow.step else { throw ProtoError("no recovery code: \(flow.step)") }
    return code
  }

  /// A server without a shell: however long he took, the bundle is dated when he finished, under the secret in force, and
  /// taken at the first try; closed in between, the app asks for the code he wrote down and goes on with it.
  @Test(arguments: [15, 120] as [Int64], [false, true]) func aPauseOnAServerWithoutAShell(minutes: Int64, closed: Bool) async throws {
    let server = Server(app: true), d = device()
    var (m, flow) = await open(server, d)
    #expect(flow.step == .tofu)
    await flow.trustOnFirstUse()
    let code = try shown(flow)
    if closed {
      (m, flow) = await open(server, d)
      server.pass(minutes)
      await flow.trustOnFirstUse()
      #expect(flow.step == .typeWritten, "not shown again: it isn't kept")
      #expect(await flow.typedWritten(code))
    } else {
      server.pass(minutes)
      flow.wroteItDown()
      #expect(await flow.typedBack(code))
    }
    let fp = try #require(server.fingerprint, "not taken: \(server.refused) \(flow.step)")
    #expect(flow.step == .done(fingerprint: fp) && d.pinnedFingerprint == fp && server.refused.isEmpty)
    #expect(server.bundles.count == 1 && server.bundles.first?["ts"]?.int == server.now)
    #expect(d.setUpDraft(now: server.now) == nil && m.setUp == nil && m.device.auditSeeds().contains { (try? Seal.publicKey(seed: $0)) == server.bundles.first?["audit_pub"]?.string })
  }

  /// A server with a shell: the terminal's code ran out meanwhile. He runs the login again and types its new code, and the
  /// recovery code he typed back already goes out with it, not shown or asked a second time.
  @Test(arguments: [15, 120] as [Int64], [false, true]) func aPauseOnAServerWithAShell(minutes: Int64, closed: Bool) async throws {
    let server = Server(app: false), d = device()
    var (m, flow) = await open(server, d)
    await flow.takeCode(server.login())
    let code = try shown(flow)
    if closed {
      (m, flow) = await open(server, d)
      server.pass(minutes)
      #expect(flow.step == .code)
      await flow.takeCode(server.login())
      #expect(flow.step == .typeWritten && server.bundles.isEmpty)
      #expect(await flow.typedWritten(code))
    } else {
      server.pass(minutes)
      flow.wroteItDown()
      #expect(await flow.typedBack(code))
      #expect(flow.step == .code && flow.answer?["text"]?.string == "login expired" && server.bundles.isEmpty)
      #expect(flow.codeNote == flow.model.word("genesis.codeEnded") + " " + flow.model.word("genesis.sameRecovery"))
      await flow.takeCode(server.login())
    }
    let sent = try #require(server.bundles.first, "\(server.refused)"), fp = try Genesis.fingerprint(DCBOR.encode(sent))
    #expect(flow.step == .compare(short: Genesis.shortFingerprint(fp)) && sent["ts"]?.int == server.now)
    server.confirm()
    await flow.follow()
    #expect(flow.step == .done(fingerprint: fp) && d.pinnedFingerprint == fp && d.setUpDraft(now: server.now) == nil && m.setUp == nil)
  }

  /// The terminal's 15 minutes end while the numbers are compared: its step again, and the same recovery code goes on.
  @Test func theTerminalGivesUpWhileHeCompares() async throws {
    let server = Server(app: false), d = device(), (_, flow) = await open(server, d)
    await flow.takeCode(server.login())
    let code = try shown(flow)
    flow.wroteItDown()
    #expect(await flow.typedBack(code))
    server.expire()
    await flow.follow()
    #expect(flow.step == .code)
    await flow.takeCode(server.login())
    guard case .compare = flow.step else { Issue.record("\(flow.step)"); return }
    let b = server.bundles
    #expect(b.count == 2 && b[0]["recovery_pub"] == b[1]["recovery_pub"] && b[0]["audit_pub"] == b[1]["audit_pub"])
  }

  /// Closed while the number is on screen, or with the answer lost: the next start finds the set-up where it stands.
  @Test func closedAfterItWasSent() async throws {
    for confirmed in [false, true] {
      let server = Server(app: false), d = device()
      let (_, first) = await open(server, d)
      await first.takeCode(server.login())
      let code = try shown(first)
      first.wroteItDown()
      server.losesTheNextAnswer()
      #expect(await first.typedBack(code))
      guard case .failed = first.step else { Issue.record("\(first.step)"); return }
      if confirmed { server.confirm() }
      let (m, flow) = await open(server, d), fp = try Genesis.fingerprint(DCBOR.encode(try #require(server.bundles.first)))
      if confirmed {
        #expect(d.pinnedFingerprint == fp && m.device.setUpDraft(now: server.now) == nil, "pinned by the first look at the server")
      } else {
        #expect(flow.step == .compare(short: Genesis.shortFingerprint(fp)) && d.pinnedFingerprint == nil)
      }
    }
  }

  /// Closed and opened: a code that isn't the one on his paper goes nowhere, however close, and the right one still does.
  /// What the recovery code opens afterwards is what this device has.
  @Test func onlyTheCodeOnHisPaperGoesOn() async throws {
    let server = Server(app: true), d = device()
    let (_, first) = await open(server, d)
    await first.trustOnFirstUse()
    let code = try shown(first), (m, flow) = await open(server, d)
    await flow.trustOnFirstUse()
    var off = try TypedCode.decode(code)
    off[15] ^= 1
    for wrong in [try TypedCode.encode(off), try TypedCode.encode(Bytes.random(16)), "", "not a code"] {
      #expect(await !flow.typedWritten(wrong) && flow.step == .typeWritten && server.bundles.isEmpty && m.setUp == nil, "\(wrong)")
    }
    #expect(await flow.typedWritten(TypedCode.grouped(code).lowercased()), "as people write it")
    let bundle = try #require(server.bundles.first), blob = try DCBOR.decode(try #require(server.blobs.first))
    let (contents, derived) = try Recovery.openBlob(blob, code: TypedCode.decode(code))
    #expect(derived.recoveryPub == bundle["recovery_pub"]?.string)
    #expect(try SoftwareSigner(scalarHex: contents.recoveryApprover).keyID == bundle["approvers"]?.array?.last?["key"]?.string)
    #expect(made(d).map(Bytes.hex) == contents.auditSeeds)
    #expect(try contents.pins == Recovery.pins(genesis: bundle, recoveryPub: derived.recoveryPub))
  }

  /// "Make a new one": another code and other keys; the one on the old paper is void from then on.
  @Test func aNewCodeVoidsTheOldPaper() async throws {
    let server = Server(app: true), d = device()
    let (_, first) = await open(server, d)
    await first.trustOnFirstUse()
    let old = try shown(first), (_, flow) = await open(server, d)
    await flow.trustOnFirstUse()
    #expect(flow.step == .typeWritten)
    await flow.makeNew()
    let new = try shown(flow)
    #expect(new != old)
    flow.wroteItDown()
    #expect(await !flow.typedBack(old) && server.bundles.isEmpty)
    // closed once more: only the new one is asked for
    let (_, again) = await open(server, d)
    await again.trustOnFirstUse()
    #expect(await !again.typedWritten(old))
    #expect(await again.typedWritten(new))
    let blob = try DCBOR.decode(try #require(server.blobs.first))
    #expect((try? Recovery.openBlob(blob, code: TypedCode.decode(old))) == nil && (try? Recovery.openBlob(blob, code: TypedCode.decode(new))) != nil)
  }

  /// Sent, closed, and the terminal's time over: the code from his paper goes on, with the audit key that went out before.
  @Test func closedAfterABundleTheTerminalNeverConfirmed() async throws {
    let server = Server(app: false), d = device(), (_, first) = await open(server, d)
    await first.takeCode(server.login())
    let code = try shown(first)
    first.wroteItDown()
    #expect(await first.typedBack(code))
    server.expire()
    let (_, flow) = await open(server, d)
    #expect(flow.step == .code)
    await flow.takeCode(server.login())
    #expect(flow.step == .typeWritten)
    #expect(await flow.typedWritten(code))
    let b = server.bundles
    #expect(b.count == 2 && b[0]["recovery_pub"] == b[1]["recovery_pub"] && b[0]["audit_pub"] == b[1]["audit_pub"])
    #expect(b[0]["approvers"]?.array?.last != b[1]["approvers"]?.array?.last, "the recovery approver's key was never kept")
    #expect(made(d).count == 1)
  }

  /// The server took a bundle whose answer was lost while the sheet stays open: the next step finds it there, done.
  @Test func aLostAnswerIsFoundAtTheNextStep() async throws {
    let server = Server(app: true), d = device(), (_, flow) = await open(server, d)
    await flow.trustOnFirstUse()
    let code = try shown(flow)
    flow.wroteItDown()
    server.losesTheNextAnswer()
    #expect(await flow.typedBack(code))
    await flow.trustOnFirstUse()
    let fp = try #require(server.fingerprint)
    #expect(flow.step == .done(fingerprint: fp) && d.pinnedFingerprint == fp && server.bundles.count == 1)
  }

  /// Done on the server while this device was away and lost its audit key: not "done", as nothing sealed to it opens here.
  @Test func doneWithoutItsAuditKeySaysSo() async throws {
    let server = Server(app: false), scalar = SoftwareSigner().scalarHex, d = ApproverDevice(service: "pause", demo: true, scalar: scalar)
    let (_, first) = await open(server, d)
    await first.takeCode(server.login())
    let code = try shown(first)
    first.wroteItDown()
    #expect(await first.typedBack(code))
    server.confirm()
    let kept = try #require(d.setUpDraft(now: server.now))
    for lost in [false, true] {
      let again = ApproverDevice(service: "pause", demo: true, scalar: scalar)
      again.keepSetUp(kept)
      if !lost { try again.keepAudit(d.auditSeeds()) }
      let m = CirclesModel(backend: server, device: again)
      m.now = { server.now }
      let flow = GenesisFlow(model: m)
      await flow.start()
      #expect(again.pinnedFingerprint == server.fingerprint)
      #expect(flow.step == (lost ? .failed(m.word("audit_key.missing")) : .done(fingerprint: server.fingerprint ?? "")) && flow.ready == !lost, "\(flow.step)")
    }
  }

  /// The recovery code and the recovery approver's key are in nothing this device keeps, at any step, and no line of the
  /// set-up writes to a log.
  @Test func theRecoveryCodeIsNeverKept() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("set-up-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let server = Server(app: false), d = device(), m = CirclesModel(backend: server, device: d, files: dir)
    m.now = { server.now }
    await m.loadState()
    let flow = GenesisFlow(model: m)
    flow.every = .milliseconds(1)
    await flow.start()
    await flow.takeCode(server.login())
    let code = try shown(flow), s = try #require(m.setUp)
    let secrets = [code, TypedCode.grouped(code), Bytes.hex(s.code), Bytes.b64u(s.code), s.code.base64EncodedString(), s.recoveryApprover.scalarHex]
      + [try Bytes.unhex(s.recoveryApprover.scalarHex)].flatMap { [Bytes.b64u($0), $0.base64EncodedString()] }
    func look(_ at: String) throws {
      let draft = try d.setUpDraft(now: server.now).map { try JSONEncoder().encode($0) }
      if let draft { #expect(Set(try #require(try Value.parse(json: draft).object).keys) == ["salt", "recoveryPub", "madeAt", "sent"], "\(at)") }
      let files = (FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).compactMap { try? Data(contentsOf: $0) }
      for kept in [draft].compactMap({ $0 }) + d.auditSeeds() + files {
        let text = String(decoding: kept, as: UTF8.self)
        #expect(!secrets.contains { text.localizedCaseInsensitiveContains($0) } && kept.range(of: s.code) == nil, "\(at)")
      }
      #expect(d.auditSeeds().allSatisfy { $0 != s.code && Bytes.hex($0) != s.recoveryApprover.scalarHex })
    }
    #expect(d.setUpDraft(now: server.now) != nil)
    try look("shown")
    flow.wroteItDown()
    #expect(await flow.typedBack(code))
    try look("sent")
    server.confirm()
    await flow.follow()
    try look("done")
    #expect(m.setUp == nil && d.setUpDraft(now: server.now) == nil)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    for f in ["SuslikKit/Circles/CirclesGenesis.swift", "SuslikKit/Circles/ApproverDevice.swift", "SuslikUI/GenesisViews.swift", "CirclesCore/Recovery.swift", "CirclesCore/Genesis.swift"] {
      let src = try String(contentsOf: root.appendingPathComponent("Sources/\(f)"), encoding: .utf8)
      #expect(!src.contains(/\b(print|debugPrint|dump|NSLog|os_log)\(|Logger|UserDefaults/), "\(f)")
    }
  }

  // MARK: a server or an app that speaks another form

  /// A server from before the form with key-agreement keys, or one after it: the app says what to update first, when the
  /// set-up opens, at the code, and right before a recovery code is made. No code is shown, none kept, nothing sent.
  @Test(arguments: [nil, 1, 3] as [Int64?], [false, true]) func anotherFormStopsTheSetUp(form: Int64?, app: Bool) async throws {
    for changes in ["before", "at the code", "at a new code"] {
      let server = Server(app: app), d = device()
      if changes == "before" { server.takes(form: form) }
      var (m, flow) = await open(server, d)
      let says = GenesisFlow.Step.failed(m.word((form ?? 1) < 2 ? "genesis.updateServer" : "genesis.updateApp"))
      #expect(m.word("genesis.updateServer") != m.word("genesis.updateApp") && !m.word("genesis.updateApp").isEmpty)
      if changes == "before" { #expect(flow.step == says) } else { #expect(flow.step == (app ? .tofu : .code)) }
      if changes == "at a new code" {
        // a code was shown before, and he asks for a new one once the server changed
        if app { await flow.trustOnFirstUse() } else { await flow.takeCode(server.login()) }
        (m, flow) = await open(server, d)
        if app { await flow.trustOnFirstUse() } else { await flow.takeCode(server.login()) }
        #expect(flow.step == .typeWritten)
        let kept = d.setUpDraft(now: server.now)
        server.takes(form: form)
        await flow.makeNew()
        #expect(flow.step == says && d.setUpDraft(now: server.now) == kept, "\(changes): \(flow.step)")
      } else {
        server.takes(form: form)
        if app { await flow.trustOnFirstUse() } else { await flow.takeCode(server.login()) }
        #expect(flow.step == says && d.setUpDraft(now: server.now) == nil && m.setUp == nil, "\(changes): \(flow.step)")
      }
      #expect(server.bundles.isEmpty && server.refused.isEmpty, "\(changes)")
    }
  }

  /// A set-up that is done is done, whatever form the server takes by now.
  @Test func whatIsDoneNeedsNoForm() async throws {
    let server = Server(app: true), d = device(), (_, flow) = await open(server, d)
    await flow.trustOnFirstUse()
    let code = try shown(flow)
    flow.wroteItDown()
    server.losesTheNextAnswer()
    #expect(await flow.typedBack(code))
    server.takes(form: 3)
    let (_, again) = await open(server, d)
    let fp = try #require(server.fingerprint)
    #expect(d.pinnedFingerprint == fp && again.step == .done(fingerprint: fp) && again.ready, "\(again.step)")
    // set up by another device of his: nothing to update for, and nothing of it is this one's
    let other = device(), (_, flow2) = await open(server, other)
    #expect(flow2.step != .failed(flow2.model.word("genesis.updateApp")) && other.pinnedFingerprint == nil, "\(flow2.step)")
  }

  /// Another set-up on the server is never taken for this device's; the draft goes after a day, and with the device.
  @Test func theDraftIsThisSetUpsOnly() async throws {
    let server = Server(app: true), d = device(), (_, flow) = await open(server, d)
    await flow.trustOnFirstUse()
    let code = try shown(flow)
    let other = device(), (_, theirs) = await open(server, other)
    await theirs.trustOnFirstUse()
    let their = try shown(theirs)
    #expect(their != code)
    theirs.wroteItDown()
    #expect(await theirs.typedBack(their))
    let (_, again) = await open(server, d)
    #expect(d.pinnedFingerprint == nil && again.step == .tofu, "another device's genesis")
    #expect(d.setUpDraft(now: server.now) != nil)
    server.pass(24 * 60)
    #expect(d.setUpDraft(now: server.now) == nil)
    d.keepSetUp(.init(salt: Data(), recoveryPub: "", madeAt: server.now))
    #expect(d.setUpDraft(now: server.now) != nil)
    d.forget()
    #expect(d.setUpDraft(now: server.now) == nil)
  }
}
