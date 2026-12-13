import Foundation

/// A pairing link: the app link `suslik://pair?server=<https URL>&code=<code>` or the landing link
/// `https://<host>/pair?code=<code>` that the QR encodes (setup contract §4, §5).
public struct PairLink: Hashable, Sendable {
  /// Normalized, always https.
  public let server: String
  /// 8 symbols of `ABCDEFGHJKMNPQRSTUVWXYZ23456789`.
  public let code: String

  /// Upper-cased, spaces and dashes dropped; nil unless 8 symbols of the contract's alphabet.
  static func cleanCode(_ typed: String) -> String? {
    let c = typed.uppercased().filter { $0 != " " && $0 != "-" }
    let alphabet = Set("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    return c.count == 8 && c.allSatisfy { alphabet.contains($0) } ? c : nil
  }

  public init?(server: String, code: String) {
    guard let s = ServerAddress.normalize(server), s.hasPrefix("https://"), let c = Self.cleanCode(code) else { return nil }
    // Both links must be buildable, so `url` and `landingURL` can never fail.
    guard URL(string: "\(s)/pair?code=\(c)") != nil, URL(string: "suslik://pair?server=\(Self.encode(s))&code=\(c)") != nil else { return nil }
    self.server = s
    self.code = c
  }

  /// Trims whitespace; reads the app link or the landing link; nil for anything else.
  public init?(string: String) {
    let t = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let comps = URLComponents(string: t), let scheme = comps.scheme?.lowercased() else { return nil }
    let items = comps.queryItems ?? []
    func param(_ name: String) -> String? { items.first { $0.name == name }?.value }
    switch scheme {
    case "suslik", "suslik-exp":   // Suslik Exp's own scheme too (AppIdentity.linkScheme)
      guard comps.host?.lowercased() == "pair", comps.path.isEmpty || comps.path == "/",
            let server = param("server"), let code = param("code") else { return nil }
      self.init(server: server, code: code)
    case "https":
      guard comps.path == "/pair", let host = comps.host, !host.isEmpty, let code = param("code") else { return nil }
      var origin = URLComponents()
      origin.scheme = "https"
      origin.host = host.lowercased()
      origin.port = comps.port
      guard let o = origin.string else { return nil }
      self.init(server: o, code: code)
    default:
      return nil
    }
  }

  private static func encode(_ s: String) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  /// `suslik://pair?server=<percent-encoded>&code=<code>`
  public var url: URL { URL(string: "suslik://pair?server=\(Self.encode(server))&code=\(code)")! }  // checked in init

  /// `<server>/pair?code=<code>`, what the QR encodes.
  public var landingURL: URL { URL(string: "\(server)/pair?code=\(code)")! }  // checked in init

  /// What the confirmation shows.
  public var host: String { URLComponents(string: server)?.host ?? server }
}
