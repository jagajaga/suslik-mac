import Foundation
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The sign-in's "Try the Demo" on the Mac (feature: auth.sign_in): the in-process demo without a restart, nothing kept,
/// and "Leave the Demo" back to the sign-in.
@MainActor @Suite(.serialized) struct TryDemoTests {
  @Test func tryTheDemoOpensTheDemoAndLeavingItGoesBackToSignIn() async throws {
    let m = AppModel(testing: ())
    #expect(m.store == nil, "the sign-in screen")

    m.openDemo()
    let store = try #require(m.store, "the demo is open, no restart")
    #expect(m.demo && AppRun.demo)
    #expect(store.backend is DemoBackend, "every answer is the in-process demo's")
    #expect(store.session.server == AppModel.demoSession.server)
    for _ in 0..<50 where store.chats.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!store.chats.isEmpty, "its chats load")

    // A second tap (or a stray one while it opens) does not open a second demo over the first.
    m.openDemo()
    #expect(m.store === store)

    // "Leave the Demo": straight back to the sign-in, nothing revoked, nothing to wait for.
    m.signOut()
    #expect(m.store == nil)
    #expect(!m.demo)
    #expect(AppRun.demo == LaunchOptions.current.demo)
    #expect(!m.signingOut)
  }

  @Test func aPairingLinkFromTheDemoLeavesIt() async throws {
    let m = AppModel.forTests(pairer: { _, _ in Session(server: "https://a.example.com", token: "t", ownerName: "A", botName: "B") })
    m.openDemo()
    #expect(m.demo)
    m.receive(PairLink(string: "suslik://pair?server=https%3A%2F%2Fa.example.com&code=K7M2QX9P")!)
    await m.confirmPair()
    #expect(m.store?.session.server == "https://a.example.com")
    #expect(!m.demo)
    #expect(AppRun.demo == LaunchOptions.current.demo)
  }

  /// One "Try the Demo" for both Apple apps: the shared sign-in draws it, and the iPhone keeps no copy of its own.
  @Test func theButtonLivesInTheSharedSignInOnly() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let login = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/LoginView.swift"), encoding: .utf8)
    #expect(login.contains("Text(\"Try the Demo\")") && login.contains("model.openDemo()"))
    for dir in ["iOS/App", "Sources/Suslik"] {
      let files = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(dir).path).filter { $0.hasSuffix(".swift") }
      for f in files {
        let text = try String(contentsOf: root.appendingPathComponent(dir).appendingPathComponent(f), encoding: .utf8)
        #expect(!text.contains("Text(\"Try the Demo\")"), "\(dir)/\(f) draws its own Try the Demo")
      }
    }
  }
}
