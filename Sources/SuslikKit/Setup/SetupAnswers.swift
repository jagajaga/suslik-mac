import Foundation
import Security

// feature: setup.local_mac

public enum AIProvider: String, CaseIterable, Sendable {
  case anthropicKey = "anthropic-key", openaiKey = "openai-key"
  case claudeSubscription = "claude-subscription", chatgptSubscription = "chatgpt-subscription"

  public var isSubscription: Bool { self == .claudeSubscription || self == .chatgptSubscription }
}

public struct SetupAnswers: Equatable, Sendable {
  /// The one port this Mac chooses on its server: the public proxy's plain HTTP port in the VM (SUSLIK_HTTP_PORT),
  /// which Funnel forwards to. The server's installer picks every other port it publishes and keeps them apart.
  public static let localHTTPPort = 8780

  public var ownerName: String
  public var timeZone: String
  public var provider: AIProvider = .anthropicKey
  public var anthropicKey = ""
  public var openaiKey = ""
  public var monthlyLimitUSD = ""

  public init(ownerName: String, timeZone: String = TimeZone.current.identifier, provider: AIProvider = .anthropicKey,
              anthropicKey: String = "", openaiKey: String = "", monthlyLimitUSD: String = "") {
    self.ownerName = ownerName; self.timeZone = timeZone; self.provider = provider
    self.anthropicKey = anthropicKey; self.openaiKey = openaiKey; self.monthlyLimitUSD = monthlyLimitUSD
  }

  public enum Problem: Equatable, Sendable { case noName, noKey, badCharacters(field: String), badLimit, badTimeZone }

  private static let forbidden: Set<Character> = ["\"", "$", "\\", "`", "\n", "\r"]
  private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
  private static func hasForbidden(_ s: String, extra: Set<Character> = []) -> Bool {
    s.contains { forbidden.contains($0) || extra.contains($0) || $0.isNewline }
  }

  private var name: String { Self.trimmed(ownerName) }
  private var tz: String { Self.trimmed(timeZone) }
  private var aKey: String { Self.trimmed(anthropicKey) }
  private var oKey: String { Self.trimmed(openaiKey) }
  private var limit: String { Self.trimmed(monthlyLimitUSD) }
  private var usesLimit: Bool { provider == .anthropicKey || provider == .openaiKey }

  public func problems() -> [Problem] {
    var out: [Problem] = []
    if name.isEmpty { out.append(.noName) }
    else if Self.hasForbidden(name, extra: [",", "="]) { out.append(.badCharacters(field: "OWNER_NAME")) }
    if provider == .anthropicKey {
      if aKey.isEmpty { out.append(.noKey) }
      else if Self.hasForbidden(aKey) { out.append(.badCharacters(field: "ANTHROPIC_API_KEY")) }
    }
    if provider == .openaiKey && oKey.isEmpty { out.append(.noKey) }
    if provider == .openaiKey && !oKey.isEmpty && Self.hasForbidden(oKey) { out.append(.badCharacters(field: "OPENAI_API_KEY")) }
    if usesLimit, limit.range(of: #"^[1-9][0-9]{0,6}$"#, options: .regularExpression) == nil { out.append(.badLimit) }
    if tz.range(of: #"^[A-Za-z0-9_+/-]{1,64}$"#, options: .regularExpression) == nil || TimeZone(identifier: tz) == nil {
      out.append(.badTimeZone)
    }
    return out
  }

  public struct Invalid: Error, Equatable, Sendable { public let problems: [Problem] }

  /// Contract §1 (the Mac's keys); throws if `problems()` is not empty.
  public func answersFile(publicName: String, fetchToken: String? = nil) throws -> String {
    let p = problems()
    guard p.isEmpty else { throw Invalid(problems: p) }
    let pub = Self.trimmed(publicName)
    if pub.isEmpty || Self.hasForbidden(pub) { throw Invalid(problems: [.badCharacters(field: "SUSLIK_PUBLIC_NAME")]) }
    let token = fetchToken.map(Self.trimmed)
    if let t = token, t.isEmpty || Self.hasForbidden(t) { throw Invalid(problems: [.badCharacters(field: "SUSLIK_FETCH_TOKEN")]) }
    var lines = [
      "OWNER_NAME=\(Self.envValue(name))",
      "OWNER_TZ=\(Self.envValue(tz))",
      "AI_PROVIDER=\(provider.rawValue)",
    ]
    if provider == .anthropicKey { lines.append("ANTHROPIC_API_KEY=\(Self.envValue(aKey))") }
    if provider == .openaiKey { lines.append("OPENAI_API_KEY=\(Self.envValue(oKey))") }
    lines.append("AI_MONTHLY_LIMIT_USD=\(usesLimit ? limit : "")")
    lines.append("SUSLIK_PUBLIC_NAME=\(Self.envValue(pub))")
    lines.append("SUSLIK_TLS=external")
    lines.append("SUSLIK_HTTP_PORT=\(Self.localHTTPPort)")
    if let t = token { lines.append("SUSLIK_FETCH_TOKEN=\(Self.envValue(t))") }
    return lines.joined(separator: "\n") + "\n"
  }

  /// installer.py env_value: quote when the value has whitespace, `,`, `=` or `#`.
  static func envValue(_ v: String) -> String {
    v.contains { $0.isWhitespace || $0 == "," || $0 == "=" || $0 == "#" } ? "\"\(v)\"" : v
  }
}

public enum SetupCode {
  /// 32 random bytes, RFC 4648 base32, no padding. Never log it.
  public static func generate() -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
    precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
    return base32(Data(bytes))
  }

  static func base32(_ d: Data) -> String {
    let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
    var out = ""; var buffer = 0; var bits = 0
    for b in d {
      buffer = (buffer << 8) | Int(b); bits += 8
      while bits >= 5 { bits -= 5; out.append(alphabet[(buffer >> bits) & 31]) }
      buffer &= (1 << bits) - 1
    }
    if bits > 0 { out.append(alphabet[(buffer << (5 - bits)) & 31]) }
    return out
  }
}
