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
/// - the **key-agreement key**, an X-Wing key (PROTOCOL.md §14) whose public half the approvers chain names by hash:
///   other devices wrap the audit keys to it;
/// - the **audit keys**, software X-Wing seeds (§6), one more with every revocation and new recovery code, opened
///   without a prompt to read sealed digest questions, verdicts and history.
///   Both kinds of seed are kept wrapped by a Secure Enclave P-256 key (HPKE; that wrap never leaves this device);
/// - the counter each envelope takes (`ctr`), never reused.
/// The demo, the tests and a device without a Secure Enclave in tests use software keys and no prompt.
public final class ApproverDevice: @unchecked Sendable {
  public enum Failure: Error, Equatable { case noEnclave, noPrompt, notMade, cancelled, notPinned
    /// Not signed: the app cannot show all of it, or it grants from something without a signed name (the word to show).
    case unshown(String)
    /// The keychain did not answer, or did not keep what was written (its status): not the same as nothing being there.
    case keychain(Int32)
  }

  private let store: Store
  let demo: Bool
  private let lock = NSLock()
  private var demoKey: SoftwareSigner?
  private var demoAudit: [Data] = []
  private var demoCtr: Int64 = 0
  private var demoAgree: Data?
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
  /// The demo device's key-agreement seed, named by the demo's genesis as its approver key is.
  static let demoAgreeSeed = Data(repeating: 0x5B, count: 32)

  /// [scalar]: a demo device's key, the demo owner's unless a test gives another, and then its key-agreement seed [agree].
  public convenience init(service: String, demo: Bool, scalar: String = demoScalar, agree: Data? = nil) {
    self.init(store: .keychain(service), demo: demo, scalar: scalar, agree: agree)
  }

  init(store: Store, demo: Bool, scalar: String = demoScalar, agree: Data? = nil) {
    self.store = store
    self.demo = demo
    if demo {
      demoKey = try? SoftwareSigner(scalarHex: scalar)
      demoAudit = [Self.demoAuditSeed]
      demoAgree = agree ?? (scalar == Self.demoScalar ? Self.demoAgreeSeed : Bytes.random(32))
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

  /// Makes the approver key (and the audit wrapping key) when there is none; → its public half. A keychain that does not
  /// answer is not "none": nothing is written over a key that may be there.
  @discardableResult
  public func ensure() throws -> String {
    if let p = pub { return p }
    if !demo, let status = try store.read("approver-v1").map({ _ in errSecDecode }) { throw Failure.keychain(status) }
    return try makeKey()
  }

  /// New approver and key-agreement keys, for a device that was removed: the chain takes neither of the old ones again.
  /// The audit seeds stay, they open his history.
  func renew() throws {
    if demo { lock.withLock { demoAgree = Bytes.random(32) } } else {
      // a wrapping key that does not open would lose the audit seeds
      _ = try heldAudit()
      try writeWrapped("agree-seed-v1", Bytes.random(32))
    }
    try makeKey()
  }

  @discardableResult
  private func makeKey() throws -> String {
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
    try store.write("approver-v1", k.dataRepresentation)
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

  // MARK: the audit keys, and the key-agreement key

  /// Adds [seeds] to the audit seeds this device keeps, newest last; one it has already stays where it is.
  public func keepAudit(_ seeds: [Data]) throws {
    let have = try heldAudit()
    let all = have + seeds.filter { !have.contains($0) }
    guard all != have else { return }
    if demo { lock.withLock { demoAudit = all }; return }
    try writeWrapped("audit-v1", all.reduce(Data(), +))
  }

  /// Every audit seed this device holds, oldest first, opened without a prompt.
  public func auditSeeds() -> [Data] { (try? heldAudit()) ?? [] }

  /// The same, telling none from a keychain that did not answer: what is written next is made from these.
  private func heldAudit() throws -> [Data] {
    if demo { return lock.withLock { demoAudit } }
    guard let d = try readWrapped("audit-v1"), d.count % 32 == 0 else { return [] }
    return stride(from: 0, to: d.count, by: 32).map { Data(d.dropFirst($0).prefix(32)) }
  }

  /// This device's key-agreement seed, made the first time it is asked for.
  func agreeSeed() throws -> Data {
    if demo {
      return lock.withLock {
        let s = demoAgree ?? Bytes.random(32)
        demoAgree = s
        return s
      }
    }
    if let d = try readWrapped("agree-seed-v1"), d.count == 32 { return d }
    let s = Bytes.random(32)
    try writeWrapped("agree-seed-v1", s)
    return s
  }

  /// This device's key-agreement public key (X-Wing, base64url): what other devices wrap the audit keys to.
  public func agreementPub() throws -> String { try Seal.publicKey(seed: agreeSeed()) }

  private static let wrapInfo = Data("suslik-device-wrap-v1".utf8)

  private func writeWrapped(_ account: String, _ d: Data) throws {
    var sender = try HPKE.Sender(recipientKey: try agreementKey().publicKey, ciphersuite: .P256_SHA256_AES_GCM_256, info: Self.wrapInfo)
    let ct = try sender.seal(d, authenticating: Data(account.utf8))
    try store.write(account, sender.encapsulatedKey + ct)
  }

  /// What is kept under [account], opened; nil when nothing is, or it can never be opened (its wrapping key is gone, or it
  /// is damaged). Anything else that keeps it from opening throws, so that nobody writes over it.
  private func readWrapped(_ account: String) throws -> Data? {
    guard let wrapped = try store.read(account), wrapped.count > 65, let blob = try store.read("agree-v1") else { return nil }
    let ka = try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob)
    var r = try HPKE.Recipient(privateKey: ka, ciphersuite: .P256_SHA256_AES_GCM_256, info: Self.wrapInfo, encapsulatedKey: wrapped.prefix(65))
    do { return try r.open(wrapped.dropFirst(65), authenticating: Data(account.utf8)) } catch CryptoKitError.authenticationFailure { return nil }
  }

  private func agreementKey() throws -> SecureEnclave.P256.KeyAgreement.PrivateKey {
    if let blob = try store.read("agree-v1") { return try SecureEnclave.P256.KeyAgreement.PrivateKey(dataRepresentation: blob) }
    guard SecureEnclave.isAvailable else { throw Failure.noEnclave }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], &error)
    else { throw Failure.noPrompt }
    let k = try SecureEnclave.P256.KeyAgreement.PrivateKey(accessControl: access)
    try store.write("agree-v1", k.dataRepresentation)
    return k
  }

  /// Everything of circles on this device goes (signing out, "Remove this device").
  public func forget() {
    lock.withLock { demoKey = nil; demoAudit = []; demoCtr = 0; demoAgree = nil; demoPin = nil; demoDraft = nil }
    for a in ["approver-v1", "agree-v1", "agree-seed-v1", "audit-v1", "ctr-v1", "pins-v1", "setup-v1"] {
      store.delete(a)
    }
  }

  // MARK: a set-up that is not done yet

  /// What this device keeps of a set-up that is not done (GenesisFlow), so that a closed app never costs him a second
  /// recovery code: enough to check the code he types from his paper, and to know the bundles that went out. Never the
  /// code itself, nor the recovery approver's key (spec §8.2, W20). Gone once the set-up is done, and after a day.
  struct SetUpDraft: Codable, Equatable, Sendable {
    /// What the code was derived with, and the recovery key it gave: only the same code gives it again.
    var salt: Data
    var recoveryPub: String
    var madeAt: Int64
    /// The fingerprints of the bundles that went out with it: whichever the server took, its answer may have been lost.
    var sent: [String] = []
  }

  static let draftFor: Int64 = 86_400_000

  func setUpDraft(now: Int64) -> SetUpDraft? {
    guard let d = demo ? lock.withLock({ demoDraft }) : try? readWrapped("setup-v1"), let s = try? JSONDecoder().decode(SetUpDraft.self, from: d) else { return nil }
    guard now - s.madeAt < Self.draftFor else { keepSetUp(nil); return nil }
    return s
  }

  func keepSetUp(_ draft: SetUpDraft?) {
    guard let draft, let d = try? JSONEncoder().encode(draft) else {
      if demo { lock.withLock { demoDraft = nil }; return }
      store.delete("setup-v1")
      return
    }
    if demo { lock.withLock { demoDraft = d } } else { try? writeWrapped("setup-v1", d) }
  }
  private var demoDraft: Data?

  // MARK: the pins: the genesis this device enrolled with

  /// The genesis fingerprint this device pinned at enrolment (or took from the device that added it): every chain is
  /// replayed from it, whatever a server says later. nil when there is none, or the keychain could not be read: then
  /// nothing is shown as verified and nothing is signed (CirclesModel).
  public var pinnedFingerprint: String? {
    get { demo ? lock.withLock { demoPin } : read("pins-v1").flatMap { String(data: $0, encoding: .utf8) } }
    set {
      if demo { lock.withLock { demoPin = newValue }; return }
      if let newValue { write("pins-v1", Data(newValue.utf8)) } else {
        store.delete("pins-v1")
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

  /// Where the keys are kept: the keychain, or a test's own.
  struct Store: Sendable {
    /// nil when there is nothing; throws when that can't be told.
    var read: @Sendable (String) throws -> Data?
    var write: @Sendable (String, Data) throws -> Void
    var delete: @Sendable (String) -> Void

    static func keychain(_ service: String) -> Store {
      @Sendable func item(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
      }
      return Store(read: { account in
        var out: CFTypeRef?
        let status = SecItemCopyMatching(item(account).merging([kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]) { a, _ in a } as CFDictionary, &out)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let d = out as? Data else { throw Failure.keychain(status) }
        return d
      }, write: { account, d in
        // changed where it stands: deleted first, a write that then failed would leave nothing
        var status = SecItemUpdate(item(account) as CFDictionary, [kSecValueData: d] as CFDictionary)
        if status == errSecItemNotFound {
          let new: [CFString: Any] = [kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
          status = SecItemAdd(item(account).merging(new) { a, _ in a } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
      }, delete: { SecItemDelete(item($0) as CFDictionary) })
    }
  }

  private func read(_ account: String) -> Data? { (try? store.read(account)) ?? nil }
  private func write(_ account: String, _ d: Data) { try? store.write(account, d) }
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
