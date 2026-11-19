import CryptoKit
import LocalAuthentication
import Security
import SuslikKit

// feature: secrets.step_up
/// This Mac's key for Settings ▸ Secrets: a P-256 key in the Secure Enclave that signs only right after Touch ID or the
/// Mac's password (`.userPresence`). The host knows its public half once the owner set it up with his authenticator
/// code. The Enclave's wrapped key (useless off this Mac) stays in the Keychain under the same name as before
/// (Settings ▸ Secrets & Payments made it), so a Mac that was set up stays set up. The demo uses an in-memory
/// software key and no prompt.
@MainActor
enum MacKey {
  private static let service = "me.jagajaga.suslik.mac", account = "secure-key-v1"
  private static var demoKey: P256.Signing.PrivateKey?

  private static var demo: Bool { LaunchOptions.current.demo }

  /// SPKI DER (base64) from the key's raw X9.63 point: the header of docs/API.md "Secrets" + the 65 bytes.
  static func spki(_ key: P256.Signing.PublicKey) -> String? { SecretsOps.spki(x963: key.x963Representation)?.base64EncodedString() }

  /// The public key (SubjectPublicKeyInfo, base64), or nil before one is made.
  static var publicKey: String? {
    if demo { return demoKey.flatMap { spki($0.publicKey) } }
    guard let blob = readBlob(), let k = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob) else { return nil }
    return spki(k.publicKey)
  }

  /// The public key, made first when there is none.
  static func ensure() throws -> String {
    if let k = publicKey { return k }
    if demo { demoKey = P256.Signing.PrivateKey(); return publicKey! }
    guard SecureEnclave.isAvailable else { throw MacKeyError.noEnclave }
    var error: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .userPresence], &error)
    else { throw MacKeyError.noPrompt }
    let k = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
    writeBlob(k.dataRepresentation)
    guard let out = spki(k.publicKey) else { throw MacKeyError.notMade }
    return out
  }

  static func forget() {
    demoKey = nil
    SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
  }

  /// Signs [payload] right after Touch ID or the password ([reason] is what the prompt says). DER, base64; nil when
  /// he cancelled.
  static func sign(_ payload: String, reason: String) async throws -> String? {
    let data = Data(payload.utf8)
    if demo {
      let k = demoKey ?? P256.Signing.PrivateKey()
      demoKey = k
      return try k.signature(for: data).derRepresentation.base64EncodedString()
    }
    guard let blob = readBlob() else { throw MacKeyError.notMade }
    let ctx = LAContext()
    ctx.localizedReason = reason
    guard ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { throw MacKeyError.noPrompt }
    return try await Task.detached {
      do {
        let k = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: ctx)
        return try k.signature(for: data).derRepresentation.base64EncodedString()
      } catch let e as LAError where e.code == .userCancel || e.code == .appCancel || e.code == .systemCancel {
        return nil
      }
    }.value
  }

  private static func readBlob() -> Data? {
    var out: CFTypeRef?
    let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                              kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
    return out as? Data
  }

  private static func writeBlob(_ d: Data) {
    forget()
    SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account, kSecValueData: d,
                kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as CFDictionary, nil)
  }
}

/// MacKey as the Secrets model asks for it.
struct MacKeySigner: SecretsSigner {
  func publicKey() async -> String? { await MacKey.publicKey }
  func ensureKey() async throws -> String { try await MacKey.ensure() }
  func sign(_ payload: String, reason: String) async throws -> String? { try await MacKey.sign(payload, reason: reason) }
  func forget() async { await MacKey.forget() }
}

enum MacKeyError: LocalizedError {
  case noEnclave, noPrompt, notMade
  var errorDescription: String? {
    switch self {
    case .noEnclave: String(localized: "This Mac has no Secure Enclave.")
    case .noPrompt: String(localized: "This Mac cannot confirm with Touch ID or its password right now.")
    case .notMade: String(localized: "Set up this Mac first.")
    }
  }
}
