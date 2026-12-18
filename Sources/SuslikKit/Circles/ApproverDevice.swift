import CirclesCore
import CryptoKit
import Foundation
#if os(iOS)
import UIKit
#endif
import LocalAuthentication
import Security

/// This device's circles keys (spec §8.2, §15.3):
/// - the **approver key**, a P-256 key in the Secure Enclave that signs only right after Face ID, Touch ID or the
///   passcode (`.userPresence`), separate from the step-up key (MacKey): one prompt per envelope, so one per batch;
/// - the **audit key**, a software X-Wing seed (PROTOCOL.md §6) kept wrapped by a Secure Enclave key-agreement key
///   (HPKE P-256, the wrap never leaves this device), opened without a prompt to read sealed digest questions,
///   verdicts and history;
/// - the counter each envelope takes (`ctr`), never reused.
/// The demo, the tests and a device without a Secure Enclave in tests use software keys and no prompt.
public final class ApproverDevice: @unchecked Sendable {
  public enum Failure: Error, Equatable { case noEnclave, noPrompt, notMade, cancelled, notPinned
    /// Not signed: the app cannot show all of it, or it grants from something without a signed name (the word to show).
    case unshown(String)
  }

  private let service: String
  private let demo: Bool
  private let lock = NSLock()
  private var demoKey: SoftwareSigner?
  private var demoAudit: Data?
  private var demoCtr: Int64 = 0
  private var demoAgree: P256.KeyAgreement.PrivateKey?
  /// The demo's confirmation before its software key signs (none by default): the demo app's `--circles-prompt` asks
  /// for Touch ID or Face ID here, and the tests cancel it. A real device's key asks in the Secure Enclave.
  public var demoPrompt: (@Sendable (String) async throws -> Void)? {
    get { lock.withLock { prompt } }
    set { lock.withLock { prompt = newValue } }
  }
  private var prompt: (@Sendable (String) async throws -> Void)?

  /// The demo's device key: the same scalar the demo server put in its genesis (DemoCircles).
  /// This device's own name (the Mac's computer name, the iPhone's), for its row before a signed name exists.
  @MainActor public static var localName: String {
    #if os(macOS)
    Host.current().localizedName ?? ProcessInfo.processInfo.hostName
    #else
    UIDevice.current.name
    #endif
  }

  public static let demoScalar = "2b4f0e9a7c3d51e8f6a2b9c4d7e0f13a5c8b2e6d9f1a4c7e0b3d6f9a2c5e8b1d"
  public static let demoAuditSeed = Data(repeating: 0x5A, count: 32)

  /// [scalar]: a demo device's key, the demo owner's unless a test gives another.
  public init(service: String, demo: Bool, scalar: String = demoScalar) {
    self.service = service
    self.demo = demo
    if demo {
      demoKey = try? SoftwareSigner(scalarHex: scalar)
      demoAudit = Self.demoAuditSeed
    }
  }

  // MARK: the approver key

  /// The approver key's public half (base64url SEC1), nil before one is made.
  public var pub: String? {
    if demo { return lock.withLock { demoKey?.pub } }
    guard let blob = read("approver-v1"), let k = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) else { return nil }
    return Keys.pub(k.publicKey)
  }

  public var keyID: String? { pub.flatMap { try? Keys.keyID($0) } }

  /// Makes the approver key (and the audit wrapping key) when there is none; → its public half.
  @discardableResult
  public func ensure() throws -> String {
    if let p = pub { return p }
    if demo {
      return lock.withLock {
        let k = SoftwareSigner()
        demoKey = k
        return k.pub
      }
    }
    guard SecureEnclave.isAvailable else { throw Failure.noEnclave }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error)
    else { throw Failure.noPrompt }
    let k = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
    write("approver-v1", k.dataRepresentation)
    return Keys.pub(k.publicKey)
  }

  /// The signer for one envelope: one prompt with [reason] when it signs.
  public func signer(reason: String) throws -> ApproverSigner {
    if demo {
      guard let k = lock.withLock({ demoKey }) else { throw Failure.notMade }
      return lock.withLock { prompt }.map { PromptedSigner(key: k, reason: reason, prompt: $0) } ?? k
    }
    guard let blob = read("approver-v1"), let p = pub else { throw Failure.notMade }
    return EnclaveSigner(blob: blob, pub: p, reason: reason)
  }

  /// The next counter for this key, above any the chains hold (`floor`, from `GET /api/v1/approvers`).
  public func nextCounter(floor: Int64) -> Int64 {
    lock.withLock {
      let stored = demo ? demoCtr : Int64(read("ctr-v1").flatMap { String(data: $0, encoding: .utf8) }.flatMap { Int64($0) } ?? 0)
      let n = max(stored, floor) + 1
      if demo { demoCtr = n } else { write("ctr-v1", Data(String(n).utf8)) }
      return n
    }
  }

  // MARK: the audit key

  /// Keeps [seed] wrapped to this device's key-agreement key.
  public func keepAudit(seed: Data) throws {
    if demo { lock.withLock { demoAudit = seed }; return }
    let ka = try agreementKey()
    var sender = try HPKE.Sender(recipientKey: ka.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: Data("suslik-audit-wrap-v1".utf8))
    let ct = try sender.seal(seed)
    write("audit-v1", sender.encapsulatedKey + ct)
  }

  /// The audit seed, opened without a prompt; nil when this device holds none.
  public func auditSeed() -> Data? {
    if demo { return lock.withLock { demoAudit } }
    guard let wrapped = read("audit-v1"), wrapped.count > 65, let blob = read("agree-v1"),
      let ka = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob),
      var r = try? HPKE.Recipient(privateKey: ka, ciphersuite: .P256_SHA256_AES_GCM_256, info: Data("suslik-audit-wrap-v1".utf8),
                                  encapsulatedKey: wrapped.prefix(65))
    else { return nil }
    return try? r.open(wrapped.dropFirst(65))
  }

  /// This device's key-agreement public key (X9.63, base64url): what another device seals the audit key to when it
  /// adds this one (`approver.add`'s `audit_wrap`).
  public func agreementPub() throws -> String {
    if demo { return Bytes.b64u(demoAgreement().publicKey.x963Representation) }
    return Bytes.b64u(try agreementKey().publicKey.x963Representation)
  }

  /// Opens an `audit_wrap` another device sealed to this one, and keeps the seed.
  public func takeAuditWrap(_ wrap: String) throws {
    let raw = try Bytes.unb64u(wrap)
    guard raw.count > 65 else { throw ProtoError("a bad audit wrap") }
    let info = Data("suslik-audit-wrap-v1".utf8)
    var r = demo
      ? try HPKE.Recipient(privateKey: demoAgreement(), ciphersuite: .P256_SHA256_AES_GCM_256, info: info, encapsulatedKey: raw.prefix(65))
      : try HPKE.Recipient(privateKey: try agreementKey(), ciphersuite: .P256_SHA256_AES_GCM_256, info: info, encapsulatedKey: raw.prefix(65))
    let v = try DCBOR.decode(try r.open(raw.dropFirst(65)))
    guard let newest = v["audit_seeds"]?.array?.last?.string else { throw ProtoError("a bad audit wrap") }
    try keepAudit(seed: try Bytes.unhex(newest))
  }

  /// Seals the audit seeds (newest last) to another device's key-agreement key: `approver.add`'s `audit_wrap`, HPKE
  /// DHKEM(P-256), info "suslik-audit-wrap-v1", plaintext dCBOR({audit_seeds: [hex]}) (PROTOCOL.md §14).
  public static func wrapAudit(seeds: [Data], to agreementPub: String) throws -> String {
    let pub = try P256.KeyAgreement.PublicKey(x963Representation: try Bytes.unb64u(agreementPub))
    var sender = try HPKE.Sender(recipientKey: pub, ciphersuite: .P256_SHA256_AES_GCM_256, info: Data("suslik-audit-wrap-v1".utf8))
    let ct = try sender.seal(try DCBOR.encode(["audit_seeds": .array(seeds.map { .text(Bytes.hex($0)) })]))
    return Bytes.b64u(sender.encapsulatedKey + ct)
  }

  private func demoAgreement() -> P256.KeyAgreement.PrivateKey {
    lock.withLock {
      let k = demoAgree ?? P256.KeyAgreement.PrivateKey()
      demoAgree = k
      return k
    }
  }

  private func agreementKey() throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
    if let blob = read("agree-v1"), let k = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob) { return k }
    guard SecureEnclave.isAvailable else { throw Failure.noEnclave }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], &error)
    else { throw Failure.noPrompt }
    let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
    write("agree-v1", k.dataRepresentation)
    return k
  }

  /// Everything of circles on this device goes (signing out, "Remove this device").
  public func forget() {
    lock.withLock { demoKey = nil; demoAudit = nil; demoCtr = 0; demoAgree = nil; demoPin = nil }
    for a in ["approver-v1", "agree-v1", "audit-v1", "ctr-v1", "pins-v1"] {
      SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: a] as CFDictionary)
    }
  }

  // MARK: the pins: the genesis this device enrolled with

  /// The genesis fingerprint this device pinned at enrolment (or took from the device that added it): every chain is
  /// replayed from it, whatever a server says later. nil when there is none, or the keychain could not be read: then
  /// nothing is shown as verified and nothing is signed (CirclesModel).
  public var pinnedFingerprint: String? {
    get { demo ? lock.withLock { demoPin } : read("pins-v1").flatMap { String(data: $0, encoding: .utf8) } }
    set {
      if demo { lock.withLock { demoPin = newValue }; return }
      if let newValue { write("pins-v1", Data(newValue.utf8)) } else {
        SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: "pins-v1"] as CFDictionary)
      }
    }
  }
  private var demoPin: String?

  /// Whether this is the demo's own device, the one its genesis names: the only device the demo pins for (a second
  /// demo device is added as a real one is).
  var isDemoOwner: Bool { demo && lock.withLock { demoKey?.scalarHex == Self.demoScalar } }

  /// Touch ID, Face ID or the passcode, once; `Failure.cancelled` when he cancels it.
  public static func confirm(_ reason: String, _ ctx: LAContext = LAContext()) async throws {
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw Failure.noPrompt }
    do {
      try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
      throw Failure.cancelled
    }
  }

  // MARK: the keychain

  private func read(_ account: String) -> Data? {
    var out: CFTypeRef?
    let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                              kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
    return out as? Data
  }

  private func write(_ account: String, _ d: Data) {
    SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
    SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecValueData: d,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary, nil)
  }
}

/// The Secure Enclave approver key for one Save: Touch ID, Face ID or the passcode once, on the first signature; the
/// same confirmation then covers the `heads.min` that follows the change (the context is evaluated once and reused),
/// so one tap is one prompt. Signatures come out as raw r‖s (CryptoKit's rawRepresentation).
final class EnclaveSigner: ApproverSigner, @unchecked Sendable {
  let blob: Data
  let pub: String
  let reason: String
  private let ctx = LAContext()
  private var evaluated = false
  private let lock = NSLock()

  init(blob: Data, pub: String, reason: String) {
    self.blob = blob
    self.pub = pub
    self.reason = reason
  }

  func sign(_ message: Data) async throws -> String {
    if !lock.withLock({ evaluated }) {
      try await ApproverDevice.confirm(reason, ctx)
      lock.withLock { evaluated = true }
    }
    let k = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: ctx)
    return Bytes.b64u(try k.signature(for: message).rawRepresentation)
  }
}

/// The demo's software key behind a confirmation, as the Secure Enclave key is: asked once per Save.
final class PromptedSigner: ApproverSigner, @unchecked Sendable {
  let key: SoftwareSigner
  let reason: String
  let prompt: @Sendable (String) async throws -> Void
  private var confirmed = false
  private let lock = NSLock()
  var pub: String { key.pub }

  init(key: SoftwareSigner, reason: String, prompt: @escaping @Sendable (String) async throws -> Void) {
    self.key = key
    self.reason = reason
    self.prompt = prompt
  }

  func sign(_ message: Data) async throws -> String {
    if !lock.withLock({ confirmed }) {
      try await prompt(reason)
      lock.withLock { confirmed = true }
    }
    return try await key.sign(message)
  }
}
