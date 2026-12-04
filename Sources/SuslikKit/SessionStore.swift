import Foundation
import Security

/// The signed-in session: the device token in the Keychain, the rest in UserDefaults.
public enum SessionStore {
  static let service = "me.jagajaga.suslik.mac"
  static let account = "device-token"
  static let metaKey = "suslik.session.meta"
  /// The server of the last session, kept after signing out (the sign-in form's and the update feed's server).
  static let lastServerKey = "suslik.session.lastServer"

  public static func load() -> Session? {
    guard let meta = UserDefaults.standard.dictionary(forKey: metaKey) as? [String: String],
          let server = meta["server"], let token = readToken() else { return nil }
    return Session(server: server, token: token, ownerName: meta["owner"] ?? "", botName: meta["bot"] ?? "Суслик")
  }

  public static func save(_ s: Session) {
    UserDefaults.standard.set(["server": s.server, "owner": s.ownerName, "bot": s.botName], forKey: metaKey)
    UserDefaults.standard.set(s.server, forKey: lastServerKey)
    writeToken(s.token)
  }

  /// The signed-in session's server, else the one last signed in to; nil on a fresh install (the app has no default
  /// server). A session saved before lastServerKey existed has only its meta, so that comes first.
  public static var lastServer: String? { lastServer(in: .standard) }

  static func lastServer(in d: UserDefaults) -> String? {
    (d.dictionary(forKey: metaKey) as? [String: String])?["server"] ?? d.string(forKey: lastServerKey)
  }

  /// Forgets the session's meta but keeps its server as the last one.
  static func forgetMeta(in d: UserDefaults) {
    if let server = lastServer(in: d) { d.set(server, forKey: lastServerKey) }
    d.removeObject(forKey: metaKey)
  }

  public static func clear() {
    forgetMeta(in: .standard)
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

/// The gateway's address as typed on the sign-in form. There is no default: a fresh install asks for it.
public enum ServerAddress {
  /// "suslik.example.com/" -> "https://suslik.example.com"; nil unless it is an http(s) address with a host (and no
  /// query or fragment, which the API paths are appended after).
  public static func normalize(_ typed: String) -> String? {
    var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    if !t.contains("://") { t = "https://" + t }
    guard var c = URLComponents(string: t), let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
          let host = c.host, !host.isEmpty, c.query == nil, c.fragment == nil else { return nil }
    while c.path.hasSuffix("/") { c.path.removeLast() }
    c.scheme = scheme
    return c.string
  }

  /// The appcast the gateway lists the Mac app's updates in (it builds it from this repository's GitHub releases):
  /// Sparkle checks the server the user signed in to, so the app carries no feed of its own.
  public static func feedURL(server: String) -> String? {
    guard let s = normalize(server) else { return nil }
    return s + "/app/mac/appcast.xml"
  }
}
