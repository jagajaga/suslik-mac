import CirclesCore
import CryptoKit
import Foundation
import Observation

/// Enrolment (spec §8.2 "The genesis", docs/API.md "The state, and the genesis"): this device makes its approver key,
/// the audit key, the recovery code, the recovery approver key and the recovery blob, and sends the genesis bundle under
/// an HMAC with the enrolment secret. It pins the component keys from the terminal's QR or typed code, never from an
/// answer; on a server without a shell (trust on first use) it takes them as published, after the warning.
///
/// Writing the recovery code down takes as long as it takes: the bundle is dated when he finishes, and whatever ran out
/// meanwhile (the terminal's code, the server's secret) is asked for again. The recovery code itself is in memory alone
/// (CirclesModel.SetUp) and never kept: closed and opened again, the app asks for the one on his paper, checks it
/// against what it did keep (ApproverDevice.SetUpDraft), and goes on with it.
@MainActor @Observable
public final class GenesisFlow {
  public enum Step: Equatable, Sendable {
    /// Waiting for the code (the Mac types it; a phone scans the QR or types it).
    case code
    /// Trust on first use: the warning first (app-local words `tofu.*`).
    case tofu
    /// The recovery code, shown once; then typed back.
    case recovery(code: String)
    case typeBack(code: String)
    /// The app was closed after it showed a code: the one he wrote down, or a new one.
    case typeWritten
    /// The bundle went out: compare this number with the terminal's.
    case compare(short: String)
    case done(fingerprint: String)
    case failed(String)
  }

  public private(set) var step: Step = .code
  public private(set) var answer: Value?
  public private(set) var working = false
  /// Set up, and the chains read: what is still to be asked is known.
  public private(set) var ready = false
  /// The terminal's code ran out, and a new one is asked for.
  public private(set) var codeEnded = false
  @ObservationIgnored let model: CirclesModel
  @ObservationIgnored private var secret: Data?
  @ObservationIgnored private var pinnedComponents: [String: String]?
  @ObservationIgnored private var draft: ApproverDevice.SetUpDraft? { didSet { model.device.keepSetUp(draft) } }
  private var setUp: CirclesModel.SetUp? { get { model.setUp } set { model.setUp = newValue } }
  /// How long between reads while the terminal confirms (2 s, as the API says); tests make it short.
  @ObservationIgnored public var every: Duration = .seconds(2)

  /// [shown]: for the captures, that step by itself, asking the server nothing.
  public init(model: CirclesModel, shown: Step? = nil) {
    self.model = model
    if let shown { (step, capture) = (shown, true) }
  }
  @ObservationIgnored private var capture = false

  public var path: String { answer?["path"]?.string ?? model.state?["host_path"]?.string ?? "terminal" }

  /// The genesis answer, read first: the app path starts with the warning.
  public func start() async {
    if capture { return }
    guard let v = try? await model.get("api/v1/circles/genesis") else { step = .failed(model.needsServer); return }
    answer = v
    model.learn(v)
    draft = model.device.setUpDraft(now: model.now())
    if draft == nil || setUp?.salt != draft?.salt { setUp = nil }
    // sent before the app was closed, or with its answer lost: from where that stands now
    if await landed(v) { return }
    switch v["state"]?.string {
    case "received", "confirmed":
      if let fp = draft?.sent.last { step = .compare(short: Genesis.shortFingerprint(fp)); return }
    default: break
    }
    // set up by another device of his: nothing is made here any more, so its form is no reason to update
    guard v["state"]?.string == "done" || fits(v) else { return }
    if v["path"]?.string == "app" { step = .tofu }
  }

  /// The form of the genesis this app makes: 2 names each device's key-agreement key (`agree_sha256`). The server says
  /// the one it takes in every answer; one that says none takes the old form.
  nonisolated static let form: Int64 = 2

  /// Whether the server takes this app's form. If not, no recovery code is made or shown and nothing is sent: the step
  /// says what to update first.
  private func fits(_ v: Value) -> Bool {
    let takes = v["form"]?.int ?? 1
    guard takes != Self.form else { return true }
    step = .failed(takes < Self.form ? model.word("genesis.updateServer") : model.word("genesis.updateApp"))
    return false
  }

  /// The server's genesis is a bundle of this set-up whose answer was lost, or the one this device has pinned since: done.
  private func landed(_ v: Value) async -> Bool {
    guard v["state"]?.string == "done", let fp = v["fingerprint"]?.string, draft?.sent.contains(fp) == true || model.device.pinnedFingerprint == fp
    else { return false }
    await finish(fp)
    return true
  }

  /// The terminal path: the QR text (`suslik-genesis:v1:<code>:<components hash>`) or the 26 characters alone.
  public func takeCode(_ text: String) async {
    working = true
    defer { working = false }
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var hash: String?
    let code: String
    if t.hasPrefix("suslik-genesis:") {
      let p = t.split(separator: ":").map(String.init)
      guard p.count == 4, p[1] == "v1" else { step = .failed(model.local("genesis.mismatch")); return }
      code = p[2]
      hash = p[3]
    } else {
      code = t
    }
    guard let s = try? TypedCode.decode(code) else { step = .failed(model.local("genesis.mismatch")); return }
    guard let v = try? await model.get("api/v1/circles/genesis"), let comps = v["components"]?.object?.compactMapValues(\.string) else {
      step = .failed(model.needsServer)
      return
    }
    answer = v
    model.learn(v)
    if await landed(v) { return }
    guard fits(v) else { return }
    guard let enc = try? DCBOR.encode(.object(comps.mapValues { .text($0) })) else { step = .failed(model.local("genesis.mismatch")); return }
    if let hash {
      guard Bytes.hex(Bytes.sha256(enc)) == hash else { step = .failed(model.local("genesis.mismatch")); return }
    } else {
      let mac = HMAC<SHA256>.authenticationCode(for: Data("suslik-components-v1".utf8) + enc, using: SymmetricKey(data: s))
      guard v["components_mac"]?.string == Bytes.b64u(Data(mac)) else { step = .failed(model.local("genesis.mismatch")); return }
    }
    secret = s
    pinnedComponents = comps
    codeEnded = false
    await goOn()
  }

  /// What the code step says beside the server's own words: that the terminal's code ran out, and that the recovery code
  /// he wrote down is the one that stays.
  public var codeNote: String? {
    let lines = [codeEnded ? model.word("genesis.codeEnded") : nil, setUp?.typed == true ? model.word("genesis.sameRecovery") : nil].compactMap { $0 }
    return lines.isEmpty ? nil : lines.joined(separator: " ")
  }

  /// Trust on first use, after he read the warning: the components as published, the HMAC under the server's fresh
  /// `tofu_secret`.
  public func trustOnFirstUse() async {
    working = true
    defer { working = false }
    guard let v = try? await model.get("api/v1/circles/genesis") else { step = .failed(model.needsServer); return }
    if await landed(v) { return }
    guard fits(v) else { return }
    guard let comps = v["components"]?.object?.compactMapValues(\.string), let s = v["tofu_secret"]?.string.flatMap({ try? Bytes.unb64u($0) }), s.count == 16
    else { step = .failed(model.needsServer); return }
    answer = v
    secret = s
    pinnedComponents = comps
    await goOn()
  }

  /// The recovery code: the one this run of the app holds, the one on his paper when the app was closed since, or a new
  /// one. Typed back before, the bundle goes out.
  private func goOn() async {
    if let s = setUp, s.salt == draft?.salt {
      if s.typed { await send() } else { show(s) }
    } else if draft != nil {
      step = .typeWritten
    } else {
      await makeNew()
    }
  }

  private func show(_ s: CirclesModel.SetUp) { step = .recovery(code: (try? TypedCode.encode(s.code)) ?? "") }

  /// A new recovery code, with new keys: one written down before is void from here on. Shown once what checks it is kept,
  /// and only for a server that takes this app's form right now.
  public func makeNew() async {
    working = true
    defer { working = false }
    guard let v = try? await model.get("api/v1/circles/genesis") else { step = .failed(model.needsServer); return }
    guard fits(v) else { return }
    do {
      let s = try await CirclesModel.SetUp.make(code: Bytes.random(16), salt: Bytes.random(16), auditSeed: Bytes.random(32))
      draft = ApproverDevice.SetUpDraft(salt: s.salt, recoveryPub: s.derived.recoveryPub, madeAt: model.now())
      setUp = s
      show(s)
    } catch { step = .failed(PlainReason.of(error)) }
  }

  /// The code from his paper, the app having been closed since it was shown: only the one that derives to the recovery
  /// key kept then goes on, with a new recovery approver key. → false when it is another.
  public func typedWritten(_ text: String) async -> Bool {
    guard let d = draft, let code = try? TypedCode.decode(text) else { return false }
    working = true
    // the audit key that went out already is this device's by now; else a new one
    let seed = d.sent.isEmpty ? nil : model.device.auditSeeds().last
    let s = try? await CirclesModel.SetUp.make(code: code, salt: d.salt, auditSeed: seed ?? Bytes.random(32))
    working = false
    guard var s, s.derived.recoveryPub == d.recoveryPub else { return false }
    s.typed = true
    setUp = s
    await send()
    return true
  }

  public func wroteItDown() {
    if case .recovery(let code) = step { step = .typeBack(code: code) }
  }

  /// The code typed back: only the same 128 bits go on. → false when it differs.
  public func typedBack(_ text: String) async -> Bool {
    guard let s = setUp, (try? TypedCode.decode(text)) == s.code else { return false }
    setUp?.typed = true
    await send()
    return true
  }

  /// Makes the bundle and its blob from the keys of this set-up, dated now, and sends it. A device whose clock is off is
  /// refused with the server's time (422 `clock`): the bundle is made once more at that time, with the same code and keys,
  /// and sent again, once.
  func send(at serverTime: Int64? = nil) async {
    guard let comps = pinnedComponents, let s = setUp, s.typed, draft?.salt == s.salt else { return }
    working = true
    defer { working = false }
    do {
      // trust on first use: the server's secret lasts 15 minutes, and he may have taken longer over the code
      if answer?["path"]?.string == "app", let v = try? await model.get("api/v1/circles/genesis") {
        guard v["components"]?.object?.compactMapValues(\.string) == comps else { step = .failed(model.local("genesis.mismatch")); return }
        guard fits(v) else { return }
        secret = v["tofu_secret"]?.string.flatMap { try? Bytes.unb64u($0) } ?? secret
        answer = v
      }
      guard let secret else { return }
      let pub = try model.device.ensure(), agree = try model.device.agreementPub()
      guard let agreeSHA = DeviceKeys.sha(agree) else { throw ProtoError("a bad key-agreement key") }
      // In this order: everything the blob's pins cover (the bundle without blob_sha256 and hmac, Recovery.pins), the
      // blob, its hash, the hmac
      var bundle: Value = [
        "v": 1,
        "approvers": [["key": .text(try Keys.keyID(pub)), "pub": .text(pub), "kind": "hardware", "agree_sha256": .text(agreeSHA)],
                      ["key": .text(s.recoveryApprover.keyID), "pub": .text(s.recoveryApprover.pub), "kind": "recovery"]],
        "audit_pub": .text(try Seal.publicKey(seed: s.auditSeed)), "recovery_pub": .text(s.derived.recoveryPub),
        "components": .object(comps.mapValues { .text($0) }), "ts": .int(serverTime ?? model.now()), "salt": .text(Bytes.salt()),
      ]
      let blobBytes = try DCBOR.encode(try Recovery.makeBlob(
        s.derived, contents: .init(recoveryApprover: s.recoveryApprover.scalarHex, auditSeeds: [Bytes.hex(s.auditSeed)],
                                   pins: try Recovery.pins(genesis: bundle, recoveryPub: s.derived.recoveryPub)), salt: s.salt))
      bundle = bundle.setting("blob_sha256", .text(Bytes.hex(Bytes.sha256(blobBytes))))
      bundle = bundle.setting("hmac", .text(try Genesis.mac(secret: secret, bundle: bundle)))
      let fp = try Genesis.fingerprint(try DCBOR.encode(bundle))
      // kept before it goes: it may land with its answer lost. The audit key too, where this device keeps its own: after
      // a restart nothing else here has it
      try model.device.keepAudit([s.auditSeed])
      guard model.device.auditSeeds().contains(s.auditSeed) else { throw ApproverDevice.Failure.notMade }
      draft?.sent.append(fp)
      let body: Value = ["session": answer?["session"] ?? .null, "bundle": bundle, "blob": .text(Bytes.b64u(blobBytes)),
                         "agree_pubs": [try Keys.keyID(pub): .text(agree)]]
      let data: Data
      do { data = try await model.backend.sectionsData("POST", "api/v1/circles/genesis", query: [], body: body.jsonData) } catch {
        let o = SignedQueue.outcome(error)
        if serverTime == nil, case .clock(_, let t) = o { await send(at: t); return }
        if case .refused(_, let code) = o, ["no_session", "not_app_path"].contains(code ?? "") { await askCodeAgain(); return }
        throw error
      }
      answer = try Value.parse(json: data)
      if answer?["state"]?.string == "done" { await finish(fp) } else { step = .compare(short: Genesis.shortFingerprint(fp)) }
    } catch {
      step = .failed(PlainReason.of(error))
    }
  }

  /// The terminal's code ran out while he was busy: its step again, with the server's words for what to do there. The
  /// recovery code he typed back stays, and goes out once the new one is in.
  private func askCodeAgain() async {
    guard let v = try? await model.get("api/v1/circles/genesis") else { step = .failed(model.needsServer); return }
    answer = v
    model.learn(v)
    secret = nil
    codeEnded = true
    step = .code
  }

  /// While the compare step is shown: read until the terminal confirmed and the anchor is written, then check that the
  /// server's fingerprint is the one this device made.
  public func follow() async {
    while !Task.isCancelled, case .compare = step {
      try? await Task.sleep(for: every)
      guard let v = try? await model.get("api/v1/circles/genesis") else { continue }
      answer = v
      switch v["state"]?.string {
      case "done":
        guard let fp = v["fingerprint"]?.string, draft?.sent.contains(fp) == true else { step = .failed(model.local("genesis.mismatch")); return }
        await finish(fp)
      case "expired": await askCodeAgain()
      case "refused": step = .failed(v["text"]?.string ?? model.local("genesis.mismatch"))
      default: break
      }
    }
  }

  private func finish(_ fp: String) async {
    if let draft { model.endSetUp(fp, draft) }
    draft = nil
    setUp = nil
    step = .done(fingerprint: fp)
    await model.loadState()
    await model.loadLogs()
    // set up, and this device lost the audit key meanwhile: it would look finished with nothing on it readable
    if let why = model.auditKeyLine { step = .failed(why); return }
    ready = true
  }
}

extension CirclesModel {
  /// A set-up under way, in memory only: the recovery code, the keys that go with it, and what the code derives to
  /// (a second's work, done once). It lives as long as the app does, so a closed sheet changes nothing.
  struct SetUp: Sendable {
    let code: Data
    let salt: Data
    let derived: Recovery.Derived
    let recoveryApprover = SoftwareSigner()
    let auditSeed: Data
    /// He typed the code back: it is not shown or asked again.
    var typed = false

    /// Off the main actor: the derivation takes about a second.
    static func make(code: Data, salt: Data, auditSeed: Data) async throws -> SetUp {
      SetUp(code: code, salt: salt, derived: try await Task.detached(priority: .userInitiated) { try Recovery.derive(code: code, salt: salt) }.value, auditSeed: auditSeed)
    }
  }

  /// The server's genesis is the bundle [draft] went out as, [fp]: pinned, and what was kept of the set-up gone (its
  /// audit key was kept before it went out). → false when it is none of this device's.
  @discardableResult
  func endSetUp(_ fp: String, _ draft: ApproverDevice.SetUpDraft) -> Bool {
    guard draft.sent.contains(fp) else { return false }
    device.pinnedFingerprint = fp
    device.keepSetUp(nil)
    setUp = nil
    return true
  }
}

// MARK: - the recovery code

extension CirclesModel {
  /// A device the chain [st] has removed gets new keys before it is added again: the chain takes a key once, for good.
  func newKeysIfRemoved(_ st: Chains.State) throws {
    if let key = device.keyID, st.gone(key, by: now()) { try device.renew() }
  }

  /// Recovery on a new device (spec §8.2 "Recovery"): the blob is fetched and opened with the typed code, and before
  /// anything the server sent is trusted its pins are compared with the genesis and the recovery key in force
  /// (Recovery.fits). They differ: nothing is pinned, kept or signed, and the screen says so. Then the recovery approver
  /// key (decrypted, used once, discarded) signs `approver.add` for this device with every audit key wrapped to it. A
  /// device the chain has already (the answer to the last try was lost) is not added twice; a removed one gets new keys.
  /// → nil when done, else why not.
  public func recover(code typed: String) async -> String? {
    guard let code = try? TypedCode.decode(typed) else { return local("genesis.mismatch") }
    guard let v = try? await get("api/v1/approvers/recovery"), let blobB64 = v["blob"]?.string, let blobBytes = try? Bytes.unb64u(blobB64),
      let blob = try? DCBOR.decode(blobBytes)
    else { return needsServer }
    // the chains replayed from the genesis the server sent: trusted only once the blob's own pins name it
    guard let logs = try? await get("api/v1/logs"), let g = logs["genesis"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let fp = try? Genesis.fingerprint(g)
    else { return needsServer }
    var l = CirclesLedger()
    l.take(logs, pinned: fp, now: now())
    guard let st = l.state, let (contents, derived) = try? Recovery.openBlob(blob, code: code),
      Recovery.fits(contents, derived, blobSHA256: Bytes.hex(Bytes.sha256(blobBytes)), state: st, now: now()),
      let rk = try? SoftwareSigner(scalarHex: contents.recoveryApprover),
      (try? newKeysIfRemoved(st)) != nil, let pub = try? device.ensure(), let key = try? Keys.keyID(pub)
    else { return local("genesis.mismatch") }
    device.pinnedFingerprint = fp
    ledger = l
    let seeds = await recoverySeeds(contents, derived, in: st)
    guard let agree = try? device.agreementPub(), let sha = DeviceKeys.sha(agree) else { return local("genesis.mismatch") }
    do {
      try device.keepAudit(DeviceKeys.ofChain(seeds, st))
      if !st.keyValid(key) || st.approvers[key]?.agreeSHA != sha {
        let c = try keyChange("approver.add", obj: "approver:\(key)", body: ["key": .text(key), "pub": .text(pub), "kind": "hardware", "agree_sha256": .text(sha)],
                              signer: rk.keyID, held: seeds)
        let (s, _) = try await sign(op: "approver.add", leaves: c.leaves, reason: "", signer: rk)
        let wire = (s.wire.object ?? [:]).merging(c.extra) { a, _ in a }.merging(["agree_pub": .text(agree)]) { a, _ in a }
        _ = try await backend.sectionsData("POST", "api/v1/approvers", query: [], body: Value.object(wire).jsonData)
      }
    } catch {
      return PlainReason.of(error)
    }
    await loadLogs()
    await loadSettings()
    return nil
  }
}
