import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The first run's "Connect your sources" on the iPhone (the Mac's ConnectSourcesSheet, shared).
@MainActor @Suite struct FirstRunPhoneTests {
  // feature: connect.setup
  /// Offered once per server, after a sign-in, when the server answers Connections; never again for that server.
  @Test func offeredOncePerServer() async throws {
    let suite = "suslik.tests.first-run"
    let d = try #require(UserDefaults(suiteName: suite))
    d.removePersistentDomain(forName: suite)
    defer { d.removePersistentDomain(forName: suite) }
    let m = PhoneModel()
    m.openDemo()
    let memory = SourcesStepMemory(defaults: d)
    await m.offerSources(memory: memory)
    #expect(m.sourcesStep?.server == "demo")
    #expect(m.sourcesStep?.seed.connections.isEmpty == false)
    m.sourcesStep = nil
    await m.offerSources(memory: memory)
    #expect(m.sourcesStep == nil, "offered again")
  }
}
