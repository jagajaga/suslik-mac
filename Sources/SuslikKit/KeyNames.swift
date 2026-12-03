import Foundation

// feature: secrets.keys
// feature: connect.list
/// What the owner reads for a server key: never its variable name (`WHATSAPP_DECRYPTION_KEY`), always what the apps call
/// it ("WhatsApp backup key"). The server sends a `label` (Secrets, Connections' `needsKeys`); the web panel's server
/// sends "", and then the name is this app's own for the key, else the first part of its description, else its words.
public enum KeyNames {
  /// A variable name as it would leak into text: upper case words joined by `_`.
  public static let variablePattern = #"\b[A-Z][A-Z0-9]*_[A-Z0-9_]+\b"#

  /// The server's own labels (the connector's catalog, jagajaga/suslik scripts/connector.py KEYS), for a server that
  /// sends none.
  public static let catalog: [String: String] = [
    "ANTHROPIC_API_KEY": "Anthropic API key", "OPENAI_API_KEY": "OpenAI API key", "ELEVENLABS_API_KEY": "ElevenLabs API key",
    "GOOGLE_OAUTH_CLIENT_ID": "Google OAuth client ID", "GOOGLE_OAUTH_CLIENT_SECRET": "Google OAuth client secret",
    "FIREFLIES_API_KEY": "Fireflies API key", "SERPAPI_KEY": "SerpApi key", "TRAVELPAYOUTS_TOKEN": "Travelpayouts API token",
    "WHATSAPP_DECRYPTION_KEY": "WhatsApp backup key", "TG_API_ID": "Telegram api_id", "TG_API_HASH": "Telegram api_hash",
    "DEEPSEEK_API_KEY": "DeepSeek API key", "TELEGRAM_BOT_TOKEN": "Telegram bot token",
  ]

  /// [key]'s name: [label] when the server gave one; else this app's; else what a per-account key is («personal»'s
  /// Google token); else the first part of [description]; else the key's words in lower case.
  public static func name(key: String, label: String = "", description: String = "") -> String {
    let l = label.trimmingCharacters(in: .whitespacesAndNewlines)
    if !l.isEmpty && !hasVariable(l) { return l }
    if let c = catalog[key] { return c }
    for (prefix, make) in perAccount {
      if key.hasPrefix(prefix), key.count > prefix.count { return make(String(key.dropFirst(prefix.count)).lowercased()) }
    }
    if let d = fromDescription(description) { return d }
    return words(key)
  }

  /// Google's and Slack's keys of one account or workspace, and another WhatsApp phone's backup key.
  private static let perAccount: [(String, @Sendable (String) -> String)] = [
    ("GOOGLE_REFRESH_TOKEN_", { String(localized: "Google token of «\($0)»") }),
    ("SLACK_USER_TOKEN_", { String(localized: "Slack «\($0)» User OAuth Token") }),
    ("SLACK_CLIENT_ID_", { String(localized: "Slack «\($0)» Client ID") }),
    ("SLACK_CLIENT_SECRET_", { String(localized: "Slack «\($0)» Client Secret") }),
    // Another WhatsApp phone's backup key, by its number's last four digits only (as the server labels it).
    ("WHATSAPP_DECRYPTION_KEY_", { String(localized: "WhatsApp backup key (+\(String($0.suffix(4))))") }),
  ]

  /// "MODULE whatsapp — the 64-character key of your backup (WhatsApp ▸ …)." → "The 64-character key of your backup":
  /// its marker ("REQUIRED —", "MODULE x —") and anything after the first sentence or bracket left out.
  static func fromDescription(_ d: String) -> String? {
    var s = withoutMarker(d)
    for stop in [". ", " (", ": ", "; "] { if let r = s.range(of: stop) { s = String(s[..<r.lowerBound]) } }
    s = s.trimmingCharacters(in: CharacterSet(charactersIn: " .")).trimmingCharacters(in: .whitespaces)
    guard !s.isEmpty, !hasVariable(s) else { return nil }
    if s.count > 60 { s = String(s.prefix(59)).trimmingCharacters(in: .whitespaces) + "…" }
    return s.prefix(1).uppercased() + s.dropFirst()
  }

  /// A description without the web panel's marker in capitals ("REQUIRED — the model…", "MODULE whatsapp — the key…"
  /// → "The model…", "The key…"): the page's sections say required and optional already.
  public static func withoutMarker(_ d: String) -> String {
    let s = d.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let dash = s.range(of: " — "), let first = s[..<dash.lowerBound].split(separator: " ").first,
          first.count > 1, first.allSatisfy({ $0.isUppercase }) else { return s }
    let rest = s[dash.upperBound...].trimmingCharacters(in: .whitespaces)
    return rest.prefix(1).uppercased() + rest.dropFirst()
  }

  /// "DEEPSEEK_API_KEY" → "Deepseek API key".
  static func words(_ key: String) -> String {
    let parts = key.split(separator: "_").map { p -> String in
      let w = p.lowercased()
      return ["api", "id", "oauth", "url", "tg"].contains(w) ? (w == "oauth" ? "OAuth" : w.uppercased()) : w
    }
    let s = parts.joined(separator: " ")
    return s.prefix(1).uppercased() + s.dropFirst()
  }

  public static func hasVariable(_ s: String) -> Bool { s.range(of: variablePattern, options: .regularExpression) != nil }

  /// [text] with every variable name in it put as [name] says ("Set WHATSAPP_DECRYPTION_KEY first" → "Set WhatsApp
  /// backup key first"): for words a server or an older one wrote with them.
  public static func words(in text: String, _ name: (String) -> String = { name(key: $0) }) -> String {
    guard hasVariable(text), let re = try? NSRegularExpression(pattern: variablePattern) else { return text }
    var out = text
    for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
      guard let r = Range(m.range, in: out) else { continue }
      out.replaceSubrange(r, with: name(String(out[r])))
    }
    return out
  }
}
