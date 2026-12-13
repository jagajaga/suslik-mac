import Foundation
import Network

/// Google's redirect back to the app: the request Google sends the browser to, `http://127.0.0.1:<port>/?code=…&state=…`
/// (or `?error=…`), read from the HTTP request line. The `state` must be the one of the consent page this sign-in
/// opened; anything else (another tab's old sign-in, a guess) is refused here before the server sees it.
public enum LoopbackRedirect: Equatable, Sendable {
  /// The consent was given: send these to the server.
  case code(code: String, state: String)
  /// Google said no (`access_denied` when he cancelled).
  case denied(String)
  /// A redirect for another sign-in than this one.
  case stateMismatch
  /// Not the redirect (the browser asking for /favicon.ico, a probe): answered 404 and waited past.
  case ignore

  /// [requestLine] "GET /?state=…&code=… HTTP/1.1"; [expectedState] the consent page's `state`, when it had one.
  public static func parse(requestLine: String, expectedState: String?) -> LoopbackRedirect {
    let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
    guard parts.count >= 2, parts[0] == "GET", let target = URLComponents(string: "http://127.0.0.1" + parts[1]),
          target.path == "/" || target.path.isEmpty else { return .ignore }
    let items = target.queryItems ?? []
    func value(_ name: String) -> String? { items.first { $0.name == name }?.value.flatMap { $0.isEmpty ? nil : $0 } }
    let state = value("state")
    if let e = value("error") {
      if let expectedState, state != expectedState { return .stateMismatch }
      return .denied(e)
    }
    guard let code = value("code") else { return .ignore }
    guard let state else { return .stateMismatch }
    if let expectedState, state != expectedState { return .stateMismatch }
    return .code(code: code, state: state)
  }

  /// The `state` of a consent page's address (the server makes it; the redirect must bring the same one back).
  public static func state(of consent: URL) -> String? {
    URLComponents(url: consent, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
  }

  /// The small page the browser shows once the redirect arrived.
  public static func page(title: String, body: String) -> String {
    func esc(_ s: String) -> String {
      s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    return """
    <!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">
    <title>\(esc(title))</title><meta name="color-scheme" content="light dark">
    <style>body{font:16px -apple-system,system-ui,sans-serif;display:flex;min-height:90vh;align-items:center;justify-content:center;margin:0}
    main{max-width:420px;padding:24px;text-align:center}h1{font-size:22px;font-weight:600;margin:0 0 8px}p{margin:0;opacity:.75}</style>
    </head><body><main><h1>\(esc(title))</h1><p>\(esc(body))</p></main></body></html>
    """
  }
}

/// A sign-in page opened over the app, for a sign-in whose answer this device's listener (LoopbackListener) catches:
/// the iPhone's ASWebAuthenticationSession (SuslikUI's SignInBrowser). `open` shows the page and tells `closed` when he
/// closed it himself; `close` takes it away once the answer came.
public struct SignInWindow {
  public let open: @MainActor (URL, _ closed: @escaping @MainActor () -> Void) -> Void
  public let close: @MainActor () -> Void

  public init(open: @escaping @MainActor (URL, _ closed: @escaping @MainActor () -> Void) -> Void, close: @escaping @MainActor () -> Void) {
    self.open = open; self.close = close
  }
}

/// A one-shot HTTP listener on 127.0.0.1 at a port the system picks, for Google's redirect (the OAuth client is of
/// type Desktop, which allows any loopback port). It answers every request: the redirect with the "go back" page,
/// anything else with 404, and hands over the first redirect of this sign-in. Never logs a request (it carries the code).
public final class LoopbackListener: @unchecked Sendable {
  private let queue = DispatchQueue(label: "suslik.connect.loopback")
  private var listener: NWListener?
  private var waiter: CheckedContinuation<LoopbackRedirect, Never>?
  private var result: LoopbackRedirect?
  private let expectedState: @Sendable () -> String?
  private let page: @Sendable (LoopbackRedirect) -> String

  /// [expectedState] is read when the redirect arrives (the consent page is known only after the listener runs);
  /// [page] is the HTML for the browser.
  public init(expectedState: @escaping @Sendable () -> String?, page: @escaping @Sendable (LoopbackRedirect) -> String) {
    self.expectedState = expectedState; self.page = page
  }

  /// Starts listening; answers the port.
  public func start() async throws -> UInt16 {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
    params.allowLocalEndpointReuse = true
    let l = try NWListener(using: params)
    listener = l
    l.newConnectionHandler = { [weak self] c in self?.serve(c) }
    return try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
      let once = Once()
      l.stateUpdateHandler = { [weak l] state in
        switch state {
        case .ready: if once.first() { k.resume(returning: l?.port?.rawValue ?? 0) }
        case .failed(let e): if once.first() { k.resume(throwing: e) }
        case .cancelled: if once.first() { k.resume(throwing: CancellationError()) }
        default: break
        }
      }
      l.start(queue: queue)
    }
  }

  /// Answers true the first time only (the listener's state handler runs on its queue).
  private final class Once: @unchecked Sendable {
    private var done = false
    func first() -> Bool { defer { done = true }; return !done }
  }

  /// The redirect address to give the server.
  public static func redirectURI(port: UInt16) -> String { "http://127.0.0.1:\(port)/" }

  /// Waits for the redirect (a code, a refusal or a mismatched state).
  public func redirect() async -> LoopbackRedirect {
    await withCheckedContinuation { k in
      queue.async {
        if let r = self.result { k.resume(returning: r) } else { self.waiter = k }
      }
    }
  }

  public func stop() {
    queue.async {
      self.listener?.cancel()
      self.listener = nil
      if let w = self.waiter { self.waiter = nil; w.resume(returning: .denied("cancelled")) }
    }
  }

  private func serve(_ c: NWConnection) {
    c.start(queue: queue)
    read(c, Data())
  }

  private func read(_ c: NWConnection, _ so: Data) {
    c.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, done, error in
      guard let self else { c.cancel(); return }
      var got = so
      if let data { got.append(data) }
      // The request line and headers are all that matters; a request bigger than 32 KB is not Google's.
      if got.range(of: Data("\r\n\r\n".utf8)) == nil && !done && error == nil && got.count < 32_768 { self.read(c, got); return }
      let line = String(decoding: got.prefix { $0 != 0x0D && $0 != 0x0A }, as: UTF8.self)
      let r = LoopbackRedirect.parse(requestLine: line, expectedState: self.expectedState())
      self.answer(c, r)
      guard r != .ignore, self.result == nil else { return }
      self.result = r
      if let w = self.waiter { self.waiter = nil; w.resume(returning: r) }
    }
  }

  private func answer(_ c: NWConnection, _ r: LoopbackRedirect) {
    let body = r == .ignore ? "Not found" : page(r)
    let status = r == .ignore ? "404 Not Found" : "200 OK"
    let type = r == .ignore ? "text/plain" : "text/html"
    let head = "HTTP/1.1 \(status)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(Data(body.utf8).count)\r\n"
      + "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
    c.send(content: Data((head + body).utf8), completion: .contentProcessed { _ in c.cancel() })
  }
}

/// The WhatsApp backup's sign-in: Google sets the cookie `oauth_token` on accounts.google.com once he signed in on
/// the EmbeddedSetup page. This picks it from the web view's cookies (and nothing else).
public enum WhatsAppSignIn {
  public static let setupURL = URL(string: "https://accounts.google.com/EmbeddedSetup")!

  public static func token(in cookies: [HTTPCookie]) -> String? {
    cookies.first { c in
      let d = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
      return c.name == "oauth_token" && d == "accounts.google.com" && !c.value.isEmpty
    }?.value
  }
}

/// A sign-in in the in-app, non-persistent web view (GoogleSignInView): the one cookie it waits for, set by the page's
/// own host (or a parent domain of it, as hosts set them), and nothing else. An extension's embedded-web sign-in names
/// its cookie (login.input); the WhatsApp backup's sign-in keeps its own stricter rule above.
public enum WebSignIn {
  /// The value of the cookie [name] that [page]'s host set; nil when there is none (or it is empty).
  public static func cookie(_ name: String, in cookies: [HTTPCookie], for page: URL) -> String? {
    guard !name.isEmpty, let host = page.host()?.lowercased() else { return nil }
    return cookies.first { c in
      let d = c.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
      return c.name == name && !c.value.isEmpty && d.contains(".") && (host == d || host.hasSuffix("." + d))
    }?.value
  }
}
