import Foundation
import Testing
@testable import SuslikKit
import SuslikUI

/// Google's link on the iPhone, when Google answers this device (a server Google cannot reach): the consent page opens
/// in the sign-in window over the app, never in Safari, which would put the app and its listener on 127.0.0.1 in the
/// background so the answer would never be heard. The window closes once the answer came; closing it by hand ends
/// the link with nothing linked.
@MainActor @Suite(.serialized) struct GoogleConnectPhoneTests {
  /// The demo server, its Google setup answering as a server Google cannot reach (`via: app`).
  final class HereBackend: SectionsBackend, @unchecked Sendable {
    let demo: DemoBackend
    init(_ demo: DemoBackend) { self.demo = demo }
    func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
      let d = try await demo.sectionsData(method, path, query: query, body: body)
      guard path.hasPrefix("api/v1/connect/google/setup"), var o = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { return d }
      o["via"] = "app"
      return try JSONSerialization.data(withJSONObject: o)
    }
  }

  /// What the sign-in window was asked to do.
  @MainActor final class Window {
    var opened: [URL] = []
    var closed = 0
    var closedByHand: (@MainActor () -> Void)?
  }

  @MainActor final class Browser { var urls: [URL] = [] }

  static func flow() async -> (GoogleSetupFlow, Window, Browser) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoGoogleSetup(fresh: false, path: "personal")
    let b = HereBackend(demo)
    let m = ConnectionsModel(backend: b, fast: 0.02, slow: 0.05)
    let browser = Browser(), w = Window()
    let f = GoogleSetupFlow(connections: m, secrets: SecretsModel(backend: b, signer: DemoSigner.shared, pollEvery: 0.02, pollFor: 0.2), start: .link,
                            demoSetUpCode: DemoSecrets.code, callTimeout: 2, linkTimeout: 5) { browser.urls.append($0) }
    f.signInWindow = SignInWindow(open: { u, closed in w.opened.append(u); w.closedByHand = closed }, close: { w.closed += 1 })
    await f.load()
    f.label = "work"
    return (f, w, browser)
  }

  static func until(_ what: () -> Bool) async {
    for _ in 0..<400 where !what() { try? await Task.sleep(nanoseconds: 20_000_000) }
  }

  // feature: connect.google
  @Test func theAnswerReachesTheAppAndTheWindowCloses() async throws {
    let (f, w, browser) = await Self.flow()
    #expect(f.setup?.via == .app && f.step == .link && f.canLink)
    f.link()
    await Self.until { !w.opened.isEmpty }
    #expect(browser.urls.isEmpty, "never Safari")
    let consent = try #require(w.opened.first)
    let q = URLComponents(url: consent, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let redirect = try #require(q.first { $0.name == "redirect_uri" }?.value)
    let state = try #require(q.first { $0.name == "state" }?.value)
    #expect(redirect.hasPrefix("http://127.0.0.1:"))
    // Google's redirect, as the sign-in window's browser sends it to this device.
    var c = try #require(URLComponents(string: redirect))
    c.queryItems = [URLQueryItem(name: "state", value: state), URLQueryItem(name: "code", value: "demo-code")]
    let (_, r) = try await URLSession.shared.data(from: try #require(c.url))
    #expect((r as? HTTPURLResponse)?.statusCode == 200)
    await Self.until { f.setup?.accounts.contains { $0.label == "work" } == true }
    #expect(f.setup?.accounts.contains { $0.label == "work" } == true, "linked")
    #expect(w.closed == 1, "the window closed once the answer came")
  }

  // feature: connect.google
  @Test func closingTheWindowEndsTheLink() async throws {
    let (f, w, _) = await Self.flow()
    f.link()
    await Self.until { w.closedByHand != nil }
    w.closedByHand?()
    await Self.until { f.connections.errors["google"] != nil }
    #expect(f.connections.errors["google"] == "Google sign-in was cancelled. Nothing was linked.")
    #expect(f.setup?.accounts.contains { $0.label == "work" } != true)
    #expect(w.closed == 0, "he closed it himself")
  }
}
