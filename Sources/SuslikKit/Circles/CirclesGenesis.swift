import CirclesCore
import CryptoKit
import Foundation
import Observation

/// Enrolment (spec §8.2 "The genesis", docs/API.md "The state, and the genesis"): this device makes its approver key,
/// the audit key, the recovery code, the recovery approver key and the recovery blob, and sends the genesis bundle under
/// an HMAC with the enrolment secret. It pins the component keys from the terminal's QR or typed code, never from an
/// answer; on a server without a shell (trust on first use) it takes them as published, after the warning.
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
    /// The bundle went out: compare this number with the terminal's.
    case compare(short: String)
    case done(fingerprint: String)
    case failed(String)
  }

  public private(set) var step: Step = .code
  public private(set) var answer: Value?
  public private(set) var working = false
  @ObservationIgnored let model: CirclesModel
  @ObservationIgnored private var secret: Data?
  @ObservationIgnored private var pinnedComponents: [String: String]?
  @ObservationIgnored private var recoveryCode: Data?
  @ObservationIgnored private var bundleFingerprint: String?
  /// How long between reads while the terminal confirms (2 s, as the API says); tests make it short.
  @ObservationIgnored public var every: Duration = .seconds(2)

  public init(model: CirclesModel) { self.model = model }

  public var path: String { answer?["path"]?.string ?? model.state?["host_path"]?.string ?? "terminal" }

  /// The genesis answer, read first: the app path starts with the warning.
  public func start() async {
    guard let v = try? await model.get("api/v1/circles/genesis") else { step = .failed(model.needsServer); return }
    answer = v
    model.learn(v)
    if v["path"]?.string == "app" { step = .tofu }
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
    guard let enc = try? DCBOR.encode(.object(comps.mapValues { .text($0) })) else { step = .failed(model.local("genesis.mismatch")); return }
    if let hash {
      guard Bytes.hex(Bytes.sha256(enc)) == hash else { step = .failed(model.local("genesis.mismatch")); return }
    } else {
      let mac = HMAC<SHA256>.authenticationCode(for: Data("suslik-components-v1".utf8) + enc, using: SymmetricKey(data: s))
      guard v["components_mac"]?.string == Bytes.b64u(Data(mac)) else { step = .failed(model.local("genesis.mismatch")); return }
    }
    secret = s
    pinnedComponents = comps
    makeRecoveryCode()
  }

  /// Trust on first use, after he read the warning: the components as published, the HMAC under the server's fresh
  /// `tofu_secret`.
  public func trustOnFirstUse() async {
    guard let v = try? await model.get("api/v1/circles/genesis"), let comps = v["components"]?.object?.compactMapValues(\.string),
      let s = v["tofu_secret"]?.string.flatMap({ try? Bytes.unb64u($0) }), s.count == 16
    else { step = .failed(model.needsServer); return }
    answer = v
    secret = s
    pinnedComponents = comps
    makeRecoveryCode()
  }

  private func makeRecoveryCode() {
    let c = Bytes.random(16)
    recoveryCode = c
    step = .recovery(code: (try? TypedCode.encode(c)) ?? "")
  }

  public func wroteItDown() {
    if case .recovery(let code) = step { step = .typeBack(code: code) }
  }

  /// The code typed back: only the same 128 bits go on. → false when it differs.
  public func typedBack(_ text: String) async -> Bool {
    guard let c = recoveryCode, (try? TypedCode.decode(text)) == c else { return false }
    await send()
    return true
  }

  /// Makes every key and the blob, and sends the bundle.
  func send() async {
    guard let secret, let comps = pinnedComponents, let code = recoveryCode else { return }
    working = true
    defer { working = false }
    do {
      let pub = try model.device.ensure()
      let auditSeed = Bytes.random(32)
      let recoveryApprover = SoftwareSigner()
      let compsHash = Bytes.hex(Bytes.sha256(try DCBOR.encode(.object(comps.mapValues { .text($0) }))))
      // The blob's pins: the components hash and the recovery key (the genesis names the blob by hash, so it cannot hold
      // the genesis's own fingerprint). The recovery key comes from the same derivation, so it is derived first.
      let salt = Bytes.random(16)
      let recoveryPub = try Recovery.derive(code: code, salt: salt).recoveryPub
      let (blob, derived) = try Recovery.makeBlob(code: code, contents: .init(recoveryApprover: recoveryApprover.scalarHex, auditSeeds: [Bytes.hex(auditSeed)],
                                                                               pins: ["components": compsHash, "recovery_pub": recoveryPub]), salt: salt)
      let blobBytes = try DCBOR.encode(blob)
      var bundle: Value = [
        "v": 1,
        "approvers": [["key": .text(try Keys.keyID(pub)), "pub": .text(pub), "kind": "hardware"],
                      ["key": .text(recoveryApprover.keyID), "pub": .text(recoveryApprover.pub), "kind": "recovery"]],
        "audit_pub": .text(try Seal.publicKey(seed: auditSeed)), "recovery_pub": .text(derived.recoveryPub),
        "components": .object(comps.mapValues { .text($0) }), "blob_sha256": .text(Bytes.hex(Bytes.sha256(blobBytes))),
        "ts": .int(model.now()), "salt": .text(Bytes.salt()), "hmac": "",
      ]
      bundle = bundle.setting("hmac", .text(try Genesis.mac(secret: secret, bundle: bundle)))
      let fp = try Genesis.fingerprint(try DCBOR.encode(bundle))
      bundleFingerprint = fp
      let body: Value = ["session": answer?["session"] ?? .null, "bundle": bundle, "blob": .text(Bytes.b64u(blobBytes))]
      let d = try await model.backend.sectionsData("POST", "api/v1/circles/genesis", query: [], body: body.jsonData)
      answer = try Value.parse(json: d)
      try model.device.keepAudit(seed: auditSeed)
      recoveryCode = nil
      step = answer?["state"]?.string == "done" ? .done(fingerprint: fp) : .compare(short: Genesis.shortFingerprint(fp))
      if case .done = step { await finish(fp) }
    } catch {
      step = .failed(PlainReason.of(error))
    }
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
        guard let fp = bundleFingerprint, v["fingerprint"]?.string == fp else { step = .failed(model.local("genesis.mismatch")); return }
        await finish(fp)
      case "refused", "expired": step = .failed(v["text"]?.string ?? model.local("genesis.mismatch"))
      default: break
      }
    }
  }

  private func finish(_ fp: String) async {
    model.device.pinnedFingerprint = fp
    step = .done(fingerprint: fp)
    await model.loadState()
    await model.loadLogs()
  }
}

// MARK: - the recovery code

extension CirclesModel {
  /// Recovery on a new device (spec §8.2 "Recovery"): the blob is fetched, checked against the hash the chains name,
  /// opened with the typed code; the recovery approver key (decrypted, used once, discarded) signs `approver.add` for
  /// this device with the newest audit key sealed to it. → nil when done, else why not.
  public func recover(code typed: String) async -> String? {
    guard let code = try? TypedCode.decode(typed) else { return local("genesis.mismatch") }
    guard let v = try? await get("api/v1/approvers/recovery"), let blobB64 = v["blob"]?.string, let blobBytes = try? Bytes.unb64u(blobB64),
      let blob = try? DCBOR.decode(blobBytes)
    else { return needsServer }
    // The genesis this blob belongs to: the logs' genesis names it by hash (or a later recovery.rotate does).
    guard let logs = try? await get("api/v1/logs"), let g = logs["genesis"]?.string.flatMap({ try? Bytes.unb64u($0) }),
      let gv = try? DCBOR.decode(g), let fp = try? Genesis.fingerprint(g)
    else { return needsServer }
    let sha = Bytes.hex(Bytes.sha256(blobBytes))
    var l = CirclesLedger()
    l.take(logs, pinned: fp, now: now())
    let named = gv["blob_sha256"]?.string == sha || l.records("approvers", op: "recovery.rotate").contains { $0.body["blob_sha256"]?.string == sha }
    guard named, let (contents, _) = try? Recovery.openBlob(blob, code: code), let rk = try? SoftwareSigner(scalarHex: contents.recoveryApprover),
      let pub = try? device.ensure(), let key = try? Keys.keyID(pub)
    else { return local("genesis.mismatch") }
    device.pinnedFingerprint = fp
    ledger = l
    let seeds = contents.auditSeeds.compactMap { try? Bytes.unhex($0) }
    let seed = seeds.last
    let wrap = seeds.isEmpty ? nil : (try? device.agreementPub()).flatMap { try? ApproverDevice.wrapAudit(seeds: seeds, to: $0) }
    var body: [String: Value] = ["key": .text(key), "pub": .text(pub), "kind": "hardware"]
    if let wrap { body["audit_wrap"] = .text(wrap) }
    if let seed { try? device.keepAudit(seed: seed) }
    let leaf = Envelope.changeLeaf(chain: "approvers", op: "approver.add", obj: "approver:\(key)", baseVersion: l.version("approvers", "approver:\(key)"),
                                   body: .object(body))
    do {
      let (s, _) = try await sign(op: "approver.add", leaves: [leaf], reason: "", signer: rk)
      _ = try await backend.sectionsData("POST", "api/v1/approvers", query: [], body: s.wire.jsonData)
    } catch {
      return PlainReason.of(error)
    }
    await loadLogs()
    await loadSettings()
    return nil
  }
}
