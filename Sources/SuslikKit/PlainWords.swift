import Foundation

/// The one way an error reaches the screen: in plain words, never "HTTP 502", an exception's text or a URLError's
/// "The operation couldn’t be completed. (NSURLErrorDomain error -1004.)". What the server says in its own `error` is
/// its own plain sentence and is shown as it is. (docs: CONTRIBUTING.md "UI truth".)
public enum PlainReason {
  /// [e] in plain words.
  public static func of(_ e: Error) -> String {
    if let g = e as? GatewayError { return PlainText.flow(g.message) }
    if let u = e as? URLError { return network(u) }
    let ns = e as NSError
    if ns.domain == NSURLErrorDomain { return network(URLError(URLError.Code(rawValue: ns.code))) }
    let text = (e as? LocalizedError)?.errorDescription ?? ns.localizedDescription
    return technical(text) ? String(localized: "Something went wrong. Try again.") : PlainText.flow(text)
  }

  /// An answer with [code] and no words of its own from the server.
  public static func status(_ code: Int) -> String {
    switch code {
    case 401: String(localized: "You're signed out. Sign in again.")
    case 403: String(localized: "Your account can't do this.")
    case 404: String(localized: "Your server doesn't have this. It may need an update.")
    case 408, 504: String(localized: "Your server took too long to answer. Try again.")
    case 409: String(localized: "This changed on your server in the meantime. Try again.")
    case 413: String(localized: "That is too big for your server.")
    case 429: String(localized: "Too many tries. Wait a little and try again.")
    case 502, 503: String(localized: "Your server is restarting or busy. Try again in a minute.")
    case 500..<600: String(localized: "Your server ran into a problem. Try again; if it keeps happening, send diagnostics.")
    default: String(localized: "Your server refused this. Try again.")
    }
  }

  /// No answer at all, by why.
  public static func network(_ u: URLError) -> String {
    switch u.code {
    // Kept as the system says it: callers tell a cancelled request from a failed one by these words (GraphProblem).
    case .cancelled: u.localizedDescription
    case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
      String(localized: "No internet connection.")
    case .timedOut: String(localized: "Your server took too long to answer. Try again.")
    case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
         .serverCertificateHasUnknownRoot, .clientCertificateRejected, .clientCertificateRequired:
      String(localized: "The secure connection to your server failed.")
    default: String(localized: "Can't reach your server right now.")
    }
  }

  /// A system or library message that means nothing to him: an error domain and code, a status number, a class name.
  static func technical(_ s: String) -> Bool {
    s.isEmpty || s.contains("Error Domain=") || s.contains("couldn’t be completed") || s.contains("couldn't be completed")
      || s.range(of: #"\b(HTTP|status|error|code|exit) ?-?\d+\b"#, options: [.regularExpression, .caseInsensitive]) != nil
      || s.range(of: #"\b[A-Za-z]+(Error|Exception)\b"#, options: .regularExpression) != nil
  }
}

/// Text the server wrote (a note, a reason, a module's blurb), shown as it came but never with a line break in the
/// middle of a sentence: a hard wrap made for another screen's width reads as a broken sentence on this one.
public enum PlainText {
  /// A newline inside a sentence becomes a space; a blank line, a line that ends a sentence and a list item stay
  /// breaks.
  public static func flow(_ s: String) -> String {
    guard s.contains("\n") else { return s }
    let lines = s.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
    var out = ""
    for (i, raw) in lines.enumerated() {
      let line = raw.trimmingCharacters(in: .whitespaces)
      guard i > 0 else { out = line; continue }
      let prev = out.split(separator: "\n", omittingEmptySubsequences: false).last.map(String.init) ?? ""
      let keepsBreak = prev.isEmpty || line.isEmpty || endsSentence(prev) || startsItem(line)
      out += (keepsBreak ? "\n" : " ") + line
    }
    return out
  }

  static func endsSentence(_ l: String) -> Bool {
    guard let c = l.last else { return true }
    return ".!?:…»\"”)".contains(c)
  }

  static func startsItem(_ l: String) -> Bool {
    l.hasPrefix("- ") || l.hasPrefix("• ") || l.hasPrefix("* ") || l.range(of: #"^\d+[.)] "#, options: .regularExpression) != nil
  }
}
