import Foundation
import Security

/// The signed-in session: the device token in the Keychain, the rest in UserDefaults.
public enum SessionStore {
  static let service = "me.jagajaga.suslik.mac"
  static let account = "device-token"
  static let metaKey = "suslik.session.meta"

  public static func load() -> Session? {
    guard let meta = UserDefaults.standard.dictionary(forKey: metaKey) as? [String: String],
          let server = meta["server"], let token = readToken() else { return nil }
    return Session(server: server, token: token, ownerName: meta["owner"] ?? "", botName: meta["bot"] ?? "Суслик")
  }

  public static func save(_ s: Session) {
    UserDefaults.standard.set(["server": s.server, "owner": s.ownerName, "bot": s.botName], forKey: metaKey)
    writeToken(s.token)
  }

  public static func clear() {
    UserDefaults.standard.removeObject(forKey: metaKey)
    SecItemDelete([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] as CFDictionary)
  }

  static func readToken() -> String? {
    var out: CFTypeRef?
    let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
                              kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne]
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return String(data: d, encoding: .utf8)
  }

  static func writeToken(_ t: String) {
    let base: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account]
    SecItemDelete(base as CFDictionary)
    var add = base
    add[kSecValueData] = Data(t.utf8)
    add[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
    SecItemAdd(add as CFDictionary, nil)
  }
}
