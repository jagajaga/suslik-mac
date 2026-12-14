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
  public enum Failure: Error, Equatable { case noEnclave, noPrompt, notMade, cancelled }

  private let service: String
  private let demo: Bool
  private let lock = NSLock()
  private var demoKey: SoftwareSigner?
  private var demoAudit: Data?
  private var demoCtr: Int64 = 0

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

  public init(service: String, demo: Bool) {
    self.service = service
    self.demo = demo
    if demo {
      demoKey = try? SoftwareSigner(scalarHex: Self.demoScalar)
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
      return k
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
    if demo { return Bytes.b64u(P256.KeyAgreement.PrivateKey().publicKey.x963Representation) }
    return Bytes.b64u(try agreementKey().publicKey.x963Representation)
  }

  /// Opens an `audit_wrap` another device sealed to this one, and keeps the seed.
  public func takeAuditWrap(_ wrap: String) throws {
    let raw = try Bytes.unb64u(wrap)
    guard raw.count > 65 else { throw ProtoError("a bad audit wrap") }
    if demo { return }
    let ka = try agreementKey()
    var r = try HPKE.Recipient(privateKey: ka, ciphersuite: .P256_SHA256_AES_GCM_256, info: Data("suslik-audit-wrap-v1".utf8),
                               encapsulatedKey: raw.prefix(65))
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

  // MARK: the pre-signed revocation (circles phase 4)

  /// The key the server seals the pre-signed revocation to: this device's key-agreement key (X9.63, base64url), the
  /// same one the audit wrap uses. The demo's stays the same for the life of the app.
  public func revocationAgreePub() throws -> String {
    if demo { return lock.withLock { Bytes.b64u(demoAgree.publicKey.x963Representation) } }
    return try agreementPub()
  }

  /// Keeps the server's `wrapped` revocation as it came: sealed to this device's key-agreement key, which never leaves
  /// the Secure Enclave. Refused (nothing kept) when it does not open, or is not a revocation of [fp].
  public func keepRevocation(wrapped: String, fp: String?) throws {
    guard let notice = openRevocation(wrapped), Revocation.isNotice(notice, fp: fp) else { throw ProtoError("a bad revocation wrap") }
    keep("revocation-v1", Data(wrapped.utf8))
  }

  /// The kept revocation notice, opened without a prompt; nil when this device keeps none.
  public func revocationNotice() -> Data? {
    kept("revocation-v1").flatMap { openRevocation(String(decoding: $0, as: UTF8.self)) }
  }

  /// The connected Susliks' endpoints, kept beside the revocation so it can reach them without the server.
  public var revocationEndpoints: [String] {
    get { kept("revocation-peers-v1").flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? [] }
    set { keep("revocation-peers-v1", (try? JSONEncoder().encode(newValue)) ?? Data("[]".utf8)) }
  }

  private func openRevocation(_ wrapped: String) -> Data? {
    if demo { return try? Revocation.open(wrapped, key: lock.withLock { demoAgree }) }
    guard let blob = read("agree-v1"), let ka = try? SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob) else { return nil }
    return try? Revocation.open(wrapped, key: ka)
  }

  private let demoAgree = P256.KeyAgreement.PrivateKey()
  private var demoKept: [String: Data] = [:]
  private func keep(_ account: String, _ d: Data) { if demo { lock.withLock { demoKept[account] = d } } else { write(account, d) } }
  private func kept(_ account: String) -> Data? { demo ? lock.withLock { demoKept[account] } : read(account) }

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
    lock.withLock { demoKey = nil; demoAudit = nil; demoCtr = 0; demoKept = [:] }
    for a in ["approver-v1", "agree-v1", "audit-v1", "ctr-v1", "pins-v1", "revocation-v1", "revocation-peers-v1"] {
      SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: a] as CFDictionary)
    }
  }

  // MARK: the pins: the genesis this device enrolled with

  /// The genesis fingerprint this device pinned at enrolment (or took from the device that added it): every chain is
  /// replayed from it, whatever a server says later.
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
      guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw ApproverDevice.Failure.noPrompt }
      do {
        try await ctx.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
      } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
        throw ApproverDevice.Failure.cancelled
      }
      lock.withLock { evaluated = true }
    }
    let k = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: ctx)
    return Bytes.b64u(try k.signature(for: message).rawRepresentation)
  }
}
