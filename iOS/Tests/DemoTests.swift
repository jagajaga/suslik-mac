// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
import SuslikKit
@testable import Suslik
import SuslikUI

/// Any request this process sends through the URL loading system while it is registered (feature: auth.demo).
nonisolated final class RequestSpy: URLProtocol, @unchecked Sendable {
  nonisolated(unsafe) static var seen: [URL] = []
  override class func canInit(with request: URLRequest) -> Bool {
    if let u = request.url { seen.append(u) }
    return false
  }
}

/// The sign-in's "Try the Demo" (feature: auth.demo): the demo inside the app, no account, nothing sent anywhere, and
/// the saved sign-in left as it was.
@MainActor @Suite(.serialized) struct DemoTests {
  @Test func tryTheDemoOpensTheDemoAndLeavingItGoesBackToSignIn() async throws {
    let before = SessionStore.load()
    let m = PhoneModel()
    m.store?.stop(); m.store = nil   // the sign-in screen, whatever this simulator had
    URLProtocol.registerClass(RequestSpy.self)
    defer { URLProtocol.unregisterClass(RequestSpy.self) }
    RequestSpy.seen = []

    m.openDemo()
    let store = try #require(m.store, "the demo is open")
    #expect(m.demo && AppRun.demo)
    #expect(store.backend is DemoBackend, "every answer is the in-process demo's")
    #expect(store.session.server == "demo")
    // Its chats and its Connections, as the screens load them.
    for _ in 0..<50 where store.chats.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    #expect(!store.chats.isEmpty)
    let connections = ConnectionsModel(backend: store.backend)
    await connections.load()
    #expect(connections.list != nil)
    #expect(RequestSpy.seen.isEmpty, "the demo sent nothing: \(RequestSpy.seen)")

    // Nothing of the demo is saved as a sign-in; the one before is untouched.
    #expect(SessionStore.load()?.token == before?.token)
    #expect(SessionStore.load()?.server == before?.server)

    m.signOut()
    #expect(m.store == nil, "back on the sign-in")
    #expect(!m.demo)
    #expect(SessionStore.load()?.token == before?.token, "leaving the demo signs nothing out")
    #expect(RequestSpy.seen.isEmpty)
  }
}
